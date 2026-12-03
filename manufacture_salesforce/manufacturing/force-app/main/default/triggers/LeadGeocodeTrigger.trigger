/**
 * Geocodes lead addresses with OpenStreetMap: marks changed addresses Pending
 * (before save) and starts the background lookup (after save).
 */
trigger LeadGeocodeTrigger on Lead(before insert, before update, after insert, after update) {
    if (Trigger.isBefore) {
        LeadGeocodeTriggerHandler.markPending(Trigger.new, Trigger.oldMap);
    } else {
        LeadGeocodeTriggerHandler.startLookups(Trigger.new);
    }
}