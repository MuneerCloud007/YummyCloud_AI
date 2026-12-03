/**
 * Account trigger logic for OpenStreetMap geocoding of the Billing Address
 * (the address the Day Plan map uses for accounts).
 *
 * Before save: a new account, or one whose Billing Address changed, gets its old
 * billing coordinates cleared and Billing Geocode Status = Pending (coordinates
 * entered in the same save are kept). After save: one AccountGeocodeBatch is
 * started to look up all Pending accounts, at most one request per second.
 */
public with sharing class AccountGeocodeTriggerHandler {
    /** Set by AccountGeocodeBatch while it saves results, so its own updates are not treated as address changes. */
    public static Boolean saving = false;
    private static Boolean startedThisTransaction = false;

    private static final List<SObjectField> ADDRESS_FIELDS = new List<SObjectField>{
        Account.BillingStreet,
        Account.BillingCity,
        Account.BillingState,
        Account.BillingPostalCode,
        Account.BillingCountry
    };

    public static void markPending(List<Account> accounts, Map<Id, Account> oldMap) {
        if (saving || !LeadGeocodingService.isActive()) {
            return;
        }
        for (Account acc : accounts) {
            Account old = oldMap == null ? null : oldMap.get(acc.Id);
            Boolean addressChanged = old == null ? hasAnyAddress(acc) : addressChanged(acc, old);
            if (!addressChanged) {
                continue;
            }
            Boolean coordinatesGiven = old == null
                ? acc.BillingLatitude != null && acc.BillingLongitude != null
                : acc.BillingLatitude != old.BillingLatitude || acc.BillingLongitude != old.BillingLongitude;
            if (coordinatesGiven && acc.BillingLatitude != null && acc.BillingLongitude != null) {
                // Coordinates came with the record (import, integration): keep them.
                acc.Billing_Geocode_Status__c = LeadGeocodingService.STATUS_FOUND;
                acc.Billing_Geocode_Message__c = 'Coordinates entered with the address.';
                continue;
            }
            // The old point belongs to the old address.
            acc.BillingLatitude = null;
            acc.BillingLongitude = null;
            acc.BillingGeocodeAccuracy = null;
            if (isGeocodable(acc)) {
                acc.Billing_Geocode_Status__c = LeadGeocodingService.STATUS_PENDING;
                acc.Billing_Geocode_Message__c = 'Waiting for the OpenStreetMap lookup.';
            } else {
                acc.Billing_Geocode_Status__c = null;
                acc.Billing_Geocode_Message__c = 'Add a Billing City or Street to place this account on the map.';
            }
        }
    }

    public static void startLookups(List<Account> accounts) {
        if (saving || startedThisTransaction || !LeadGeocodingService.isActive()) {
            return;
        }
        Boolean anyPending = false;
        for (Account acc : accounts) {
            anyPending |= acc.Billing_Geocode_Status__c == LeadGeocodingService.STATUS_PENDING;
        }
        // From inside async Apex the running batch's finish() picks the new Pending accounts up.
        if (!anyPending || System.isBatch() || System.isFuture() || System.isQueueable() || System.isScheduled()) {
            return;
        }
        AccountGeocodeBatch.startIfIdle();
        startedThisTransaction = true;
    }

    /** A Street, City or PIN Code is needed (a State or Country alone is not a usable location). */
    public static Boolean isGeocodable(Account acc) {
        return String.isNotBlank(acc.BillingStreet) || String.isNotBlank(acc.BillingCity) || String.isNotBlank(acc.BillingPostalCode);
    }

    private static Boolean hasAnyAddress(Account acc) {
        for (SObjectField field : ADDRESS_FIELDS) {
            if (String.isNotBlank((String) acc.get(field))) {
                return true;
            }
        }
        return false;
    }

    /** True when the address really changed: extra spaces and upper / lower case do not count. */
    @TestVisible
    private static Boolean addressChanged(Account acc, Account old) {
        for (SObjectField field : ADDRESS_FIELDS) {
            if (normalize((String) acc.get(field)) != normalize((String) old.get(field))) {
                return true;
            }
        }
        return false;
    }

    private static String normalize(String value) {
        return value == null ? '' : value.normalizeSpace().toLowerCase();
    }
}