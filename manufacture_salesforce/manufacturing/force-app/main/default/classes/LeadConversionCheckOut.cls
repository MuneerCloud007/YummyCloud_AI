/**
 * Called by LeadConversionTrigger. If the current user is checked in at a
 * converted lead, checks them out with the SAME address/location as the
 * check-in (distance 0, expense 0) and clears their open check-in marker.
 */
public without sharing class LeadConversionCheckOut {
    public static void checkOutOpenVisits(Set<Id> convertedLeadIds) {
        if (convertedLeadIds == null || convertedLeadIds.isEmpty()) {
            return;
        }

        Id userId = UserInfo.getUserId();
        List<Check_In__c> openVisits = [
            SELECT Id, Device_Check_In_Latitude__c, Device_Check_In_Longitude__c,
                   Check_In_Accuracy_M__c, Check_In_Location_Source__c, Check_In_Address__c
            FROM Check_In__c
            WHERE Lead__c IN :convertedLeadIds
              AND Salesperson__c = :userId
              AND Status__c = 'In Progress'
        ];
        if (openVisits.isEmpty()) {
            return;
        }

        for (Check_In__c visit : openVisits) {
            visit.Status__c = 'Completed';
            visit.Check_Out_Time__c = Datetime.now();
            visit.Check_Out_Address__c = visit.Check_In_Address__c;
            visit.Device_Check_Out_Latitude__c = visit.Device_Check_In_Latitude__c;
            visit.Device_Check_Out_Longitude__c = visit.Device_Check_In_Longitude__c;
            visit.Device_Check_Out_Location_Captured_At__c = Datetime.now();
            visit.Check_Out_Accuracy_M__c = visit.Check_In_Accuracy_M__c;
            visit.Check_Out_Location_Source__c = visit.Check_In_Location_Source__c;
            visit.Distance_Travelled_Km__c = 0;
            visit.Travel_Expense__c = 0;
            visit.TravelNote__c = 'Auto checked out: lead converted';
            visit.Open_Visit_Key__c = null; // frees the user to check in again
        }
        update openVisits;

        // So the Lead header button shows "Check In" again
        update new User(Id = userId, Open_Check_In_Lead__c = null, Open_Check_In_Account__c = null);
    }
}