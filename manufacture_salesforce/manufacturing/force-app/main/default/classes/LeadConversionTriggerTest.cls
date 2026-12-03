/**
 * Database.convertLead cannot be used in tests in this org (the
 * "FL Web-to-Lead" flow's async path keeps new test leads "in use by workflow"),
 * so the check-out logic is tested by calling LeadConversionCheckOut directly.
 */
@IsTest
private class LeadConversionTriggerTest {
    @IsTest
    static void updateDoesNotCountAsConversion() {
        Lead lead = new Lead(LastName = 'Test', Company = 'Akash Test Co');
        insert lead;

        Test.startTest();
        lead.Status = 'Working';
        update lead;
        Test.stopTest();

        Assert.isFalse([SELECT IsConverted FROM Lead WHERE Id = :lead.Id].IsConverted);
    }

    @IsTest
    static void checksOutOpenVisitAtSameAddress() {
        Lead lead = new Lead(LastName = 'Test', Company = 'Akash Test Co');
        insert lead;
        Id userId = UserInfo.getUserId();
        Check_In__c visit = new Check_In__c(
            Lead__c = lead.Id,
            Salesperson__c = userId,
            Status__c = 'In Progress',
            Check_In_Date__c = Date.today(),
            Check_In_Time__c = Datetime.now(),
            Device_Check_In_Latitude__c = 12.9716,
            Device_Check_In_Longitude__c = 77.5946,
            Check_In_Address__c = 'MG Road, Bengaluru',
            Open_Visit_Key__c = String.valueOf(userId)
        );
        insert visit;

        Test.startTest();
        LeadConversionCheckOut.checkOutOpenVisits(new Set<Id>{ lead.Id });
        Test.stopTest();

        Check_In__c result = [
            SELECT Status__c, Check_Out_Time__c, Check_Out_Address__c,
                   Device_Check_Out_Latitude__c, Device_Check_Out_Longitude__c,
                   Distance_Travelled_Km__c, Open_Visit_Key__c
            FROM Check_In__c WHERE Id = :visit.Id
        ];
        Assert.areEqual('Completed', result.Status__c);
        Assert.isNotNull(result.Check_Out_Time__c);
        Assert.areEqual('MG Road, Bengaluru', result.Check_Out_Address__c);
        Assert.areEqual(12.9716, result.Device_Check_Out_Latitude__c);
        Assert.areEqual(77.5946, result.Device_Check_Out_Longitude__c);
        Assert.areEqual(0, result.Distance_Travelled_Km__c);
        Assert.isNull(result.Open_Visit_Key__c);
        Assert.isNull([SELECT Open_Check_In_Lead__c FROM User WHERE Id = :userId].Open_Check_In_Lead__c);
    }

    @IsTest
    static void notCheckedInDoesNothing() {
        Lead lead = new Lead(LastName = 'Test', Company = 'Akash Test Co');
        insert lead;
        LeadConversionCheckOut.checkOutOpenVisits(new Set<Id>{ lead.Id });
        LeadConversionCheckOut.checkOutOpenVisits(new Set<Id>());
        Assert.areEqual(0, [SELECT COUNT() FROM Check_In__c]);
    }
}