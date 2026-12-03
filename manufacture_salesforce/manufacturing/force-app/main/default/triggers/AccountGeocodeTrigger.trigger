/**
 * Geocodes account Billing Addresses with OpenStreetMap: marks changed addresses
 * Pending (before save) and starts the background lookup (after save).
 */
trigger AccountGeocodeTrigger on Account(before insert, before update, after insert, after update) {
    if (Trigger.isBefore) {
        AccountGeocodeTriggerHandler.markPending(Trigger.new, Trigger.oldMap);
    } else {
        AccountGeocodeTriggerHandler.startLookups(Trigger.new);
    }
}