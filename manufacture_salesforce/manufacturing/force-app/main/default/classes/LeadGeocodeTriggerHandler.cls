/**
 * Lead trigger logic for OpenStreetMap geocoding.
 *
 * Before save: a new lead, or a lead whose address changed, gets its old
 * coordinates cleared and Geocode Status = Pending (coordinates entered in the
 * same save are kept as Manual). After save: one LeadGeocodeBatch is started to
 * look up all Pending leads, one lead per transaction, at most one request per
 * second.
 */
public with sharing class LeadGeocodeTriggerHandler {
    /** Set by LeadGeocodeBatch while it saves results, so its own updates are not treated as address changes. */
    public static Boolean saving = false;
    private static Boolean startedThisTransaction = false;

    private static final List<SObjectField> ADDRESS_FIELDS = new List<SObjectField>{
        Lead.Street,
        Lead.City,
        Lead.State,
        Lead.PostalCode,
        Lead.Country
    };

    public static void markPending(List<Lead> leads, Map<Id, Lead> oldMap) {
        if (saving || !LeadGeocodingService.isActive()) {
            return;
        }
        for (Lead lead : leads) {
            if (lead.IsConverted) {
                continue;
            }
            Lead old = oldMap == null ? null : oldMap.get(lead.Id);
            Boolean addressChanged = old == null ? hasAnyAddress(lead) : addressChanged(lead, old);
            if (!addressChanged) {
                continue;
            }
            Boolean coordinatesGiven = old == null
                ? lead.Latitude != null && lead.Longitude != null
                : lead.Latitude != old.Latitude || lead.Longitude != old.Longitude;
            if (coordinatesGiven && lead.Latitude != null && lead.Longitude != null) {
                // Coordinates came with the record (import, integration): keep them.
                lead.Geocode_Source__c = LeadGeocodingService.SOURCE_MANUAL;
                lead.Geocode_Status__c = LeadGeocodingService.STATUS_FOUND;
                lead.Geocode_Message__c = 'Coordinates entered with the address.';
                continue;
            }
            // The old point belongs to the old address.
            lead.Latitude = null;
            lead.Longitude = null;
            lead.GeocodeAccuracy = null;
            lead.Geocode_Source__c = null;
            lead.Geocoded_At__c = null;
            if (LeadGeocodingService.isGeocodable(lead)) {
                lead.Geocode_Status__c = LeadGeocodingService.STATUS_PENDING;
                lead.Geocode_Message__c = 'Waiting for the OpenStreetMap lookup.';
            } else {
                lead.Geocode_Status__c = null;
                lead.Geocode_Message__c = 'Add a City or Street to place this lead on the map.';
            }
        }
    }

    public static void startLookups(List<Lead> leads) {
        if (saving || startedThisTransaction || !LeadGeocodingService.isActive()) {
            return;
        }
        Boolean anyPending = false;
        for (Lead lead : leads) {
            anyPending |= lead.Geocode_Status__c == LeadGeocodingService.STATUS_PENDING;
        }
        // From inside async Apex the running batch's finish() picks the new Pending leads up.
        if (!anyPending || System.isBatch() || System.isFuture() || System.isQueueable() || System.isScheduled()) {
            return;
        }
        LeadGeocodeBatch.startIfIdle();
        startedThisTransaction = true;
    }

    private static Boolean hasAnyAddress(Lead lead) {
        for (SObjectField field : ADDRESS_FIELDS) {
            if (String.isNotBlank((String) lead.get(field))) {
                return true;
            }
        }
        return false;
    }

    /** True when the address really changed: extra spaces and upper / lower case do not count. */
    @TestVisible
    private static Boolean addressChanged(Lead lead, Lead old) {
        for (SObjectField field : ADDRESS_FIELDS) {
            if (normalize((String) lead.get(field)) != normalize((String) old.get(field))) {
                return true;
            }
        }
        return false;
    }

    private static String normalize(String value) {
        return value == null ? '' : value.normalizeSpace().toLowerCase();
    }
}