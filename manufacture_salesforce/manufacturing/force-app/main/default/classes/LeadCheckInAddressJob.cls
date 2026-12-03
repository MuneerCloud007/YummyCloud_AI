/**
 * Fills Check_In_Address__c / Check_Out_Address__c from the device GPS.
 *
 * Runs asynchronously because callouts are not allowed after the check-in DML,
 * and so the salesperson never waits on the external service.
 */
public with sharing class LeadCheckInAddressJob implements Queueable, Database.AllowsCallouts {
    /** OpenStreetMap allows about one lookup per second; a missed name is retried once, a minute later. */
    private static final Integer MAX_ATTEMPTS = 2;
    private static final Integer RETRY_DELAY_MINUTES = 1;

    private final Set<Id> checkInIds;
    private final Integer attempt;

    public LeadCheckInAddressJob(Set<Id> checkInIds) {
        this(checkInIds, 1);
    }

    private LeadCheckInAddressJob(Set<Id> checkInIds, Integer attempt) {
        this.checkInIds = checkInIds;
        this.attempt = attempt;
    }

    /** Queue a lookup for one visit; skipped when the async limit is reached. */
    public static void enqueue(Id checkInId) {
        if (checkInId != null && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
            System.enqueueJob(new LeadCheckInAddressJob(new Set<Id>{ checkInId }));
        }
    }

    public void execute(QueueableContext context) {
        List<Check_In__c> updates = new List<Check_In__c>();
        Set<Id> missed = new Set<Id>();
        for (Check_In__c visit : [
            SELECT
                Id,
                Device_Check_In_Latitude__c,
                Device_Check_In_Longitude__c,
                Device_Check_Out_Latitude__c,
                Device_Check_Out_Longitude__c,
                Check_In_Address__c,
                Check_Out_Address__c
            FROM Check_In__c
            WHERE Id IN :checkInIds
        ]) {
            Check_In__c updated = new Check_In__c(Id = visit.Id);
            Boolean changed = false;

            if (String.isBlank(visit.Check_In_Address__c) && visit.Device_Check_In_Latitude__c != null) {
                updated.Check_In_Address__c = FieldSalesGeocodingService.reverseGeocode(
                    visit.Device_Check_In_Latitude__c,
                    visit.Device_Check_In_Longitude__c
                );
                changed |= updated.Check_In_Address__c != null;
                if (updated.Check_In_Address__c == null) {
                    missed.add(visit.Id);
                }
            }
            if (String.isBlank(visit.Check_Out_Address__c) && visit.Device_Check_Out_Latitude__c != null) {
                updated.Check_Out_Address__c = FieldSalesGeocodingService.reverseGeocode(
                    visit.Device_Check_Out_Latitude__c,
                    visit.Device_Check_Out_Longitude__c
                );
                changed |= updated.Check_Out_Address__c != null;
                if (updated.Check_Out_Address__c == null) {
                    missed.add(visit.Id);
                }
            }
            if (changed) {
                updates.add(updated);
            }
        }
        // Addresses are system-derived, so they are written in system mode.
        Database.update(updates, false, AccessLevel.SYSTEM_MODE);

        // Chained jobs cannot run inside Apex tests.
        if (!missed.isEmpty() && attempt < MAX_ATTEMPTS && !Test.isRunningTest()) {
            System.enqueueJob(new LeadCheckInAddressJob(missed, attempt + 1), RETRY_DELAY_MINUTES);
        }
    }
}