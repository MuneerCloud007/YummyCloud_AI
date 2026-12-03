@IsTest
private class AccountCheckInControllerTest {
    @IsTest
    static void openLeadVisitBlocksAccountCheckIn() {
        Lead lead = new Lead(LastName = 'Existing Visit', Company = 'Test');
        Account account = new Account(Name = 'Account Visit', BillingCity = 'Kolkata');
        insert new List<SObject>{ lead, account };
        insert new Check_In__c(Lead__c = lead.Id, Salesperson__c = UserInfo.getUserId(), Status__c = LeadCheckInController.STATUS_IN_PROGRESS,
            Check_In_Date__c = Date.today(), Check_In_Time__c = Datetime.now(), Device_Check_In_Latitude__c = 22.57, Device_Check_In_Longitude__c = 88.36,
            Open_Visit_Key__c = String.valueOf(UserInfo.getUserId()));

        LeadCheckInController.TravelState state = AccountCheckInController.getTravelState(account.Id);
        Assert.areEqual(LeadCheckInController.ACTION_CHECK_OUT, state.nextAction);
        Assert.areEqual(lead.Id, state.openVisit.leadId);
        try {
            AccountCheckInController.checkIn(account.Id, 22.57, 88.36, 10, LeadCheckInController.SOURCE_MOBILE);
            Assert.fail('An open Lead visit must block an Account check-in.');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Existing Visit'));
        }
    }

    @IsTest
    static void accountBillingAddressIsSavedForTheMap() {
        Account account = new Account(Name = 'Mapped Account', BillingStreet = '312 Constitution Place', BillingCity = 'Austin', BillingState = 'TX', BillingPostalCode = '78767', BillingCountry = 'USA', BillingLatitude = 30.2672, BillingLongitude = -97.7431, BillingGeocodeAccuracy = 'Address');
        insert account;

        Datetime checkInGpsTime = Datetime.now().addMinutes(-5);
        LeadCheckInController.CheckInResponse response = AccountCheckInController.checkInWithCapturedAt(account.Id, 30.2673, -97.7432, 10, checkInGpsTime, LeadCheckInController.SOURCE_MOBILE);
        Check_In__c saved = [SELECT Account_Latitude_Snapshot__c, Account_Longitude_Snapshot__c, Account_Address_Snapshot__c, Account_Geocode_Accuracy__c, Device_Check_In_Location_Captured_At__c FROM Check_In__c WHERE Id = :response.checkInId];
        Assert.areEqual(30.2672, saved.Account_Latitude_Snapshot__c);
        Assert.areEqual(-97.7431, saved.Account_Longitude_Snapshot__c);
        Assert.isTrue(saved.Account_Address_Snapshot__c.contains('Austin'));
        Assert.areEqual('Address', saved.Account_Geocode_Accuracy__c);
        Assert.areEqual(checkInGpsTime, saved.Device_Check_In_Location_Captured_At__c);

        Datetime checkOutGpsTime = Datetime.now().addMinutes(-2);
        LeadCheckInController.CheckInResponse checkedOut = AccountCheckInController.checkOutCurrentVisitWithCapturedAt(30.2674, -97.7433, 10, checkOutGpsTime, LeadCheckInController.SOURCE_MOBILE, 'Account visit complete');
        Assert.areEqual(LeadCheckInController.STATUS_COMPLETED, checkedOut.status);
        Assert.isNotNull(checkedOut.checkOutTime);
        Assert.areEqual(checkOutGpsTime, [SELECT Device_Check_Out_Location_Captured_At__c FROM Check_In__c WHERE Id = :response.checkInId].Device_Check_Out_Location_Captured_At__c);
    }
}