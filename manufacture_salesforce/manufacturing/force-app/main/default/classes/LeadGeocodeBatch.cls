/**
 * Looks up every Pending lead address with OpenStreetMap, one lead per execute
 * (scope 1), so requests stay sequential from a single job, as the Nominatim
 * policy requires. LeadGeocodingService keeps at least 1.1 s between requests.
 *
 * Start it with LeadGeocodeBatch.startIfIdle(); only one runs (or waits to run) at
 * a time. Leads saved while it runs, and lookups that failed for a passing
 * reason, are handled by a follow-up run scheduled one minute after finish().
 * LeadGeocodeBatch.backfill() queues existing leads that have no coordinates.
 */
public with sharing class LeadGeocodeBatch implements Database.Batchable<SObject>, Database.AllowsCallouts, Database.Stateful {
    /**
     * One lead per transaction keeps requests sequential. Apex tests allow only one
     * execute per batch, so tests use one chunk.
     */
    @TestVisible
    private static final Integer SCOPE = Test.isRunningTest() ? 200 : 1;

    /** A callout that fails for a passing reason (timeout, connection reset) is tried this many times. */
    @TestVisible
    private static final Integer MAX_ATTEMPTS = 3;
    private static final String RETRY_PREFIX = 'Lookup failed (attempt ';
    private static final String FOLLOW_UP_JOB = 'LeadGeocodeBatch follow-up';

    private final Datetime startedAt = Datetime.now();
    /** Lookup results of this run, saved in finish(). */
    private final Map<Id, Lead> results = new Map<Id, Lead>();
    private Integer found = 0;
    private Integer notFound = 0;
    private Integer errors = 0;
    private Integer requests = 0;

    /** Starts a run unless one is already queued, running or scheduled. Returns the job Id, or null. */
    public static Id startIfIdle() {
        if (isBusy()) {
            return null;
        }
        return Database.executeBatch(new LeadGeocodeBatch(), SCOPE);
    }

    /** True while a run is queued or running, or a follow-up run is scheduled (it will pick up new Pending leads). */
    private static Boolean isBusy() {
        Integer running = [
            SELECT COUNT()
            FROM AsyncApexJob
            WHERE ApexClass.Name = 'LeadGeocodeBatch' AND JobType = 'BatchApex' AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
        ];
        Integer scheduled = [
            SELECT COUNT()
            FROM CronTrigger
            WHERE CronJobDetail.Name LIKE :(FOLLOW_UP_JOB + '%') AND State IN ('WAITING', 'ACQUIRED', 'EXECUTING')
        ];
        return running > 0 || scheduled > 0;
    }

    /** Attempt number recorded in a retry message ("Lookup failed (attempt 2 of 3)…"), 0 when none. */
    @TestVisible
    private static Integer attemptsSoFar(String message) {
        if (message == null || !message.startsWith(RETRY_PREFIX)) {
            return 0;
        }
        String digits = message.removeStart(RETRY_PREFIX).substringBefore(' ');
        return digits.isNumeric() ? Integer.valueOf(digits) : 0;
    }

    /**
     * One-time fill for existing leads: marks every open lead with a Street, City or
     * PIN Code but no coordinates as Pending and starts a run.
     */
    public static Integer backfill() {
        List<Lead> leads = new List<Lead>();
        for (Lead lead : [
            SELECT Id, Street, City, PostalCode
            FROM Lead
            WHERE IsConverted = FALSE AND Latitude = NULL AND (Street != NULL OR City != NULL OR PostalCode != NULL)
        ]) {
            leads.add(
                new Lead(Id = lead.Id, Geocode_Status__c = LeadGeocodingService.STATUS_PENDING, Geocode_Message__c = 'Waiting for the OpenStreetMap lookup.')
            );
        }
        LeadGeocodeTriggerHandler.saving = true;
        try {
            Database.update(leads, false, AccessLevel.SYSTEM_MODE);
        } finally {
            LeadGeocodeTriggerHandler.saving = false;
        }
        startIfIdle();
        return leads.size();
    }

    public Database.QueryLocator start(Database.BatchableContext context) {
        return Database.getQueryLocator(
            [
                SELECT Id
                FROM Lead
                WHERE Geocode_Status__c = :LeadGeocodingService.STATUS_PENDING AND IsConverted = FALSE
                ORDER BY LastModifiedDate
            ]
        );
    }

    public void execute(Database.BatchableContext context, List<Lead> scope) {
        if (!LeadGeocodingService.isActive()) {
            return;
        }
        List<Lead> leads = [
            SELECT Id, Street, City, State, PostalCode, Country, Geocode_Status__c, Geocode_Message__c
            FROM Lead
            WHERE Id IN :scope AND Geocode_Status__c = :LeadGeocodingService.STATUS_PENDING
        ];
        // Results are only remembered here and saved in finish(): Salesforce can run several chunks in one
        // transaction, and a save before the next chunk's callout fails it with "uncommitted work pending".
        for (Lead lead : leads) {
            LeadGeocodingService.Result result = LeadGeocodingService.geocode(lead);
            requests += result.requests;
            Lead updated = new Lead(Id = lead.Id, Geocoded_At__c = Datetime.now(), Geocode_Message__c = result.message);
            if (result.found) {
                found++;
                updated.Latitude = result.latitude;
                updated.Longitude = result.longitude;
                updated.GeocodeAccuracy = result.accuracy;
                updated.Geocode_Source__c = LeadGeocodingService.SOURCE_OPENSTREETMAP;
                updated.Geocode_Status__c = LeadGeocodingService.STATUS_FOUND;
            } else if (result.error && result.transient && attemptsSoFar(lead.Geocode_Message__c) + 1 < MAX_ATTEMPTS) {
                // A callout that failed for a passing reason (timeout, connection reset): try again a minute later.
                Integer attempt = attemptsSoFar(lead.Geocode_Message__c) + 1;
                updated.Geocode_Status__c = LeadGeocodingService.STATUS_PENDING;
                updated.Geocode_Message__c = (RETRY_PREFIX + attempt + ' of ' + MAX_ATTEMPTS + '); retrying in a minute. ' + result.message).abbreviate(255);
            } else if (result.error) {
                errors++;
                updated.Geocode_Status__c = LeadGeocodingService.STATUS_ERROR;
            } else {
                notFound++;
                updated.Geocode_Status__c = LeadGeocodingService.STATUS_NOT_FOUND;
            }
            results.put(updated.Id, updated);
        }
    }

    public void finish(Database.BatchableContext context) {
        saveResults();
        System.debug(
            LoggingLevel.INFO,
            'Lead geocoding run: found=' + found + ' notFound=' + notFound + ' errors=' + errors + ' requests=' + requests
        );
        // Leads saved while this run was going were not in its query; run again for them.
        if (Test.isRunningTest() || !LeadGeocodingService.isActive()) {
            return;
        }
        Integer waiting = [
            SELECT COUNT()
            FROM Lead
            WHERE Geocode_Status__c = :LeadGeocodingService.STATUS_PENDING AND IsConverted = FALSE AND LastModifiedDate >= :startedAt
        ];
        if (waiting > 0) {
            // A minute's pause before the follow-up gives a passing failure time to clear.
            System.scheduleBatch(new LeadGeocodeBatch(), FOLLOW_UP_JOB + ' ' + Datetime.now().getTime(), 1, SCOPE);
        }
    }

    /** Saves every lookup result of this run in one go (finish() has no callouts after it). */
    @TestVisible
    private void saveResults() {
        if (results.isEmpty()) {
            return;
        }
        // Results are system-derived; the trigger must not treat them as an address change.
        LeadGeocodeTriggerHandler.saving = true;
        try {
            for (Database.SaveResult saved : Database.update(results.values(), false, AccessLevel.SYSTEM_MODE)) {
                if (!saved.isSuccess()) {
                    System.debug(LoggingLevel.WARN, 'Lead geocode not saved: ' + saved.getErrors());
                }
            }
        } finally {
            LeadGeocodeTriggerHandler.saving = false;
        }
        results.clear();
    }
}