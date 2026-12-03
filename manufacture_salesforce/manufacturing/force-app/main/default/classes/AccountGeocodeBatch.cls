/**
 * Looks up every Pending account Billing Address with OpenStreetMap, one account
 * per execute (scope 1), so requests stay sequential as the Nominatim policy
 * requires. The lookup itself is LeadGeocodingService.geocode (same queries,
 * same 1.1 s pacing), given the billing address.
 *
 * Start it with AccountGeocodeBatch.startIfIdle(); only one runs (or waits to run)
 * at a time. AccountGeocodeBatch.backfill() queues existing accounts that have a
 * Billing Address but no coordinates.
 */
public without sharing class AccountGeocodeBatch implements Database.Batchable<SObject>, Database.AllowsCallouts, Database.Stateful {
    /** One account per transaction keeps requests sequential. Apex tests allow only one execute per batch. */
    @TestVisible
    private static final Integer SCOPE = Test.isRunningTest() ? 200 : 1;

    @TestVisible
    private static final Integer MAX_ATTEMPTS = 3;
    private static final String RETRY_PREFIX = 'Lookup failed (attempt ';
    private static final String FOLLOW_UP_JOB = 'AccountGeocodeBatch follow-up';

    private final Datetime startedAt = Datetime.now();
    /** Lookup results of this run, saved in finish(). */
    private final Map<Id, Account> results = new Map<Id, Account>();
    private Integer found = 0;
    private Integer notFound = 0;
    private Integer errors = 0;
    private Integer requests = 0;

    /** Starts a run unless one is already queued, running or scheduled. Returns the job Id, or null. */
    public static Id startIfIdle() {
        if (isBusy()) {
            return null;
        }
        return Database.executeBatch(new AccountGeocodeBatch(), SCOPE);
    }

    private static Boolean isBusy() {
        Integer running = [
            SELECT COUNT()
            FROM AsyncApexJob
            WHERE ApexClass.Name = 'AccountGeocodeBatch' AND JobType = 'BatchApex' AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
        ];
        Integer scheduled = [
            SELECT COUNT()
            FROM CronTrigger
            WHERE CronJobDetail.Name LIKE :(FOLLOW_UP_JOB + '%') AND State IN ('WAITING', 'ACQUIRED', 'EXECUTING')
        ];
        return running > 0 || scheduled > 0;
    }

    @TestVisible
    private static Integer attemptsSoFar(String message) {
        if (message == null || !message.startsWith(RETRY_PREFIX)) {
            return 0;
        }
        String digits = message.removeStart(RETRY_PREFIX).substringBefore(' ');
        return digits.isNumeric() ? Integer.valueOf(digits) : 0;
    }

    /**
     * One-time fill for existing accounts: marks every account with a Billing
     * Street, City or PIN Code but no billing coordinates as Pending and starts a run.
     */
    public static Integer backfill() {
        List<Account> accounts = new List<Account>();
        for (Account acc : [
            SELECT Id
            FROM Account
            WHERE BillingLatitude = NULL AND (BillingStreet != NULL OR BillingCity != NULL OR BillingPostalCode != NULL)
            WITH SYSTEM_MODE
        ]) {
            accounts.add(
                new Account(
                    Id = acc.Id,
                    Billing_Geocode_Status__c = LeadGeocodingService.STATUS_PENDING,
                    Billing_Geocode_Message__c = 'Waiting for the OpenStreetMap lookup.'
                )
            );
        }
        AccountGeocodeTriggerHandler.saving = true;
        try {
            Database.update(accounts, false, AccessLevel.SYSTEM_MODE);
        } finally {
            AccountGeocodeTriggerHandler.saving = false;
        }
        startIfIdle();
        return accounts.size();
    }

    public Database.QueryLocator start(Database.BatchableContext context) {
        return Database.getQueryLocator(
            [
                SELECT Id
                FROM Account
                WHERE Billing_Geocode_Status__c = :LeadGeocodingService.STATUS_PENDING
                WITH SYSTEM_MODE
                ORDER BY LastModifiedDate
            ]
        );
    }

    public void execute(Database.BatchableContext context, List<Account> scope) {
        if (!LeadGeocodingService.isActive()) {
            return;
        }
        List<Account> accounts = [
            SELECT Id, BillingStreet, BillingCity, BillingState, BillingPostalCode, BillingCountry, Billing_Geocode_Message__c
            FROM Account
            WHERE Id IN :scope AND Billing_Geocode_Status__c = :LeadGeocodingService.STATUS_PENDING
            WITH SYSTEM_MODE
        ];
        // Results are saved in finish(): a save before the next chunk's callout fails with "uncommitted work pending".
        for (Account acc : accounts) {
            // Same lookup as leads: the billing address in the shape the service reads (never saved).
            Lead address = new Lead(
                Street = acc.BillingStreet,
                City = acc.BillingCity,
                State = acc.BillingState,
                PostalCode = acc.BillingPostalCode,
                Country = acc.BillingCountry
            );
            LeadGeocodingService.Result result = LeadGeocodingService.geocode(address);
            requests += result.requests;
            Account updated = new Account(Id = acc.Id, Billing_Geocode_Message__c = result.message);
            if (result.found) {
                found++;
                updated.BillingLatitude = result.latitude;
                updated.BillingLongitude = result.longitude;
                updated.BillingGeocodeAccuracy = result.accuracy;
                updated.Billing_Geocode_Status__c = LeadGeocodingService.STATUS_FOUND;
            } else if (result.error && result.transient && attemptsSoFar(acc.Billing_Geocode_Message__c) + 1 < MAX_ATTEMPTS) {
                Integer attempt = attemptsSoFar(acc.Billing_Geocode_Message__c) + 1;
                updated.Billing_Geocode_Status__c = LeadGeocodingService.STATUS_PENDING;
                updated.Billing_Geocode_Message__c = (RETRY_PREFIX + attempt + ' of ' + MAX_ATTEMPTS + '); retrying in a minute. ' + result.message).abbreviate(255);
            } else if (result.error) {
                errors++;
                updated.Billing_Geocode_Status__c = LeadGeocodingService.STATUS_ERROR;
            } else {
                notFound++;
                updated.Billing_Geocode_Status__c = LeadGeocodingService.STATUS_NOT_FOUND;
            }
            results.put(updated.Id, updated);
        }
    }

    public void finish(Database.BatchableContext context) {
        saveResults();
        System.debug(
            LoggingLevel.INFO,
            'Account geocoding run: found=' + found + ' notFound=' + notFound + ' errors=' + errors + ' requests=' + requests
        );
        if (Test.isRunningTest() || !LeadGeocodingService.isActive()) {
            return;
        }
        // Accounts saved while this run was going were not in its query; run again for them.
        Integer waiting = [
            SELECT COUNT()
            FROM Account
            WHERE Billing_Geocode_Status__c = :LeadGeocodingService.STATUS_PENDING AND LastModifiedDate >= :startedAt
            WITH SYSTEM_MODE
        ];
        if (waiting > 0) {
            System.scheduleBatch(new AccountGeocodeBatch(), FOLLOW_UP_JOB + ' ' + Datetime.now().getTime(), 1, SCOPE);
        }
    }

    @TestVisible
    private void saveResults() {
        if (results.isEmpty()) {
            return;
        }
        AccountGeocodeTriggerHandler.saving = true;
        try {
            for (Database.SaveResult saved : Database.update(results.values(), false, AccessLevel.SYSTEM_MODE)) {
                if (!saved.isSuccess()) {
                    System.debug(LoggingLevel.WARN, 'Account geocode not saved: ' + saved.getErrors());
                }
            }
        } finally {
            AccountGeocodeTriggerHandler.saving = false;
        }
        results.clear();
    }
}