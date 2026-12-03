/** Account counterpart to LeadCheckInController. A shared Open_Visit_Key__c keeps one visit open per salesperson across Leads and Accounts. */
public with sharing class AccountCheckInController {
    private static final Integer MAX_ROWS = 200;

    @AuraEnabled
    public static LeadCheckInController.TravelState getTravelState(Id accountId) {
        try {
            Account account = getAccount(accountId);
            LeadCheckInController.TravelState state = new LeadCheckInController.TravelState();
            state.leadId = account.Id;
            state.leadName = account.Name;
            state.hasAddress = String.isNotBlank(account.BillingStreet) || String.isNotBlank(account.BillingCity);
            state.addressProblem = state.hasAddress ? null : 'Add the account Billing City (or Billing Street) before checking in.';
            state.hasLocation = FieldSalesDistanceService.isValidCoordinate(account.BillingLatitude, account.BillingLongitude);
            state.isConverted = false;
            state.locationLevel = state.hasLocation ? LeadCheckInController.LEVEL_EXACT : LeadCheckInController.LEVEL_NONE;
            Check_In__c open = findOpen(UserInfo.getUserId());
            state.nextAction = open == null ? LeadCheckInController.ACTION_CHECK_IN : LeadCheckInController.ACTION_CHECK_OUT;
            if (open != null) state.openVisit = response(open);
            sync(UserInfo.getUserId(), open == null ? null : open.Lead__c, open == null ? null : open.Account__c);
            return state;
        } catch (Exception e) { throw handled(e); }
    }

    @AuraEnabled
    public static LeadCheckInController.CheckInResponse checkIn(Id accountId, Decimal deviceLatitude, Decimal deviceLongitude, Decimal deviceAccuracy, String locationSource) {
        return checkInWithCapturedAt(accountId, deviceLatitude, deviceLongitude, deviceAccuracy, Datetime.now(), locationSource);
    }

    @AuraEnabled
    public static LeadCheckInController.CheckInResponse checkInWithCapturedAt(
        Id accountId,
        Decimal deviceLatitude,
        Decimal deviceLongitude,
        Decimal deviceAccuracy,
        Datetime locationCapturedAt,
        String locationSource
    ) {
        try {
            Account account = getAccount(accountId);
            if (String.isBlank(account.BillingStreet) && String.isBlank(account.BillingCity)) throw new FieldSalesException('Add the account Billing City (or Billing Street) before checking in.');
            Id userId = UserInfo.getUserId();
            Check_In__c open = findOpen(userId);
            if (open != null) throw new FieldSalesException('You are still checked in at ' + visitName(open) + '. Check out there before starting a new visit.');
            LeadCheckInController.DeviceFix fix = new LeadCheckInController.DeviceFix(deviceLatitude, deviceLongitude, deviceAccuracy, locationSource, locationCapturedAt);
            Boolean hasLocation = FieldSalesDistanceService.isValidCoordinate(account.BillingLatitude, account.BillingLongitude);
            Check_In__c visit = new Check_In__c(Account__c = account.Id, Salesperson__c = userId, Check_In_Date__c = Date.today(), Check_In_Time__c = Datetime.now(), Status__c = LeadCheckInController.STATUS_IN_PROGRESS,
                Device_Check_In_Latitude__c = fix.latitude, Device_Check_In_Longitude__c = fix.longitude, Check_In_Accuracy_M__c = fix.accuracy, Check_In_Location_Source__c = fix.source,
                Device_Check_In_Location_Captured_At__c = fix.capturedAt,
                Account_Latitude_Snapshot__c = hasLocation ? account.BillingLatitude : null, Account_Longitude_Snapshot__c = hasLocation ? account.BillingLongitude : null,
                Account_Address_Snapshot__c = formatBillingAddress(account), Account_Geocode_Accuracy__c = hasLocation ? account.BillingGeocodeAccuracy : null,
                Distance_Travelled_Km__c = 0, Travel_Expense__c = 0, Rate_Per_Km__c = LeadCheckInController.getTravelRate(), Open_Visit_Key__c = String.valueOf(userId));
            insert visit;
            LeadCheckInAddressJob.enqueue(visit.Id);
            sync(userId, null, account.Id);
            return response(query(visit.Id));
        } catch (Exception e) { throw handled(e); }
    }

    @AuraEnabled
    public static LeadCheckInController.CheckInResponse checkOutCurrentVisit(Decimal deviceLatitude, Decimal deviceLongitude, Decimal deviceAccuracy, String locationSource, String notes) {
        return checkOutCurrentVisitWithCapturedAt(deviceLatitude, deviceLongitude, deviceAccuracy, Datetime.now(), locationSource, notes);
    }

    @AuraEnabled
    public static LeadCheckInController.CheckInResponse checkOutCurrentVisitWithCapturedAt(
        Decimal deviceLatitude,
        Decimal deviceLongitude,
        Decimal deviceAccuracy,
        Datetime locationCapturedAt,
        String locationSource,
        String notes
    ) {
        try {
            Check_In__c visit = findOpen(UserInfo.getUserId());
            if (visit == null) throw new FieldSalesException('You have no open visit to check out of.');
            if (visit.Account__c == null) throw new FieldSalesException('You are checked in at a Lead. Open that Lead and check out there.');
            LeadCheckInController.DeviceFix fix = new LeadCheckInController.DeviceFix(deviceLatitude, deviceLongitude, deviceAccuracy, locationSource, null, locationCapturedAt);
            Decimal km = FieldSalesDistanceService.haversineKm(visit.Device_Check_In_Latitude__c, visit.Device_Check_In_Longitude__c, fix.latitude, fix.longitude).setScale(2);
            Decimal rate = visit.Rate_Per_Km__c == null ? LeadCheckInController.getTravelRate() : visit.Rate_Per_Km__c;
            update new Check_In__c(Id=visit.Id, Status__c=LeadCheckInController.STATUS_COMPLETED, Open_Visit_Key__c=null, Check_Out_Time__c=Datetime.now(), Device_Check_Out_Latitude__c=fix.latitude, Device_Check_Out_Longitude__c=fix.longitude, Check_Out_Accuracy_M__c=fix.accuracy, Check_Out_Location_Source__c=fix.source, Device_Check_Out_Location_Captured_At__c=fix.capturedAt, TravelNote__c=notes, Distance_Travelled_Km__c=km, Rate_Per_Km__c=rate, Travel_Expense__c=LeadCheckInController.calculateTravelExpense(km, rate));
            LeadCheckInAddressJob.enqueue(visit.Id);
            sync(UserInfo.getUserId(), null, null);
            return response(query(visit.Id));
        } catch (Exception e) { throw handled(e); }
    }

    @AuraEnabled public static List<LeadCheckInController.CheckInRow> getMyCheckIns(Id accountId) {
        getAccount(accountId); Id userId = UserInfo.getUserId(); List<LeadCheckInController.CheckInRow> result = new List<LeadCheckInController.CheckInRow>();
        for (Check_In__c v : [SELECT Id, Name, Status__c, Check_In_Time__c, Check_Out_Time__c, Check_Out_Address__c, Device_Check_Out_Latitude__c, Device_Check_Out_Longitude__c, Distance_Travelled_Km__c, Travel_Expense__c FROM Check_In__c WHERE Account__c=:accountId AND Salesperson__c=:userId ORDER BY Check_In_Time__c DESC LIMIT :MAX_ROWS]) {
            LeadCheckInController.CheckInRow r=new LeadCheckInController.CheckInRow(); r.id=v.Id;r.name=v.Name;r.status=v.Status__c;r.checkInTime=v.Check_In_Time__c;r.checkOutTime=v.Check_Out_Time__c;r.checkOutAddress=v.Check_Out_Address__c;r.checkOutLatitude=v.Device_Check_Out_Latitude__c;r.checkOutLongitude=v.Device_Check_Out_Longitude__c;r.distanceKm=v.Distance_Travelled_Km__c;r.travelExpense=v.Travel_Expense__c;result.add(r);
        } return result;
    }

    private static Account getAccount(Id id) { if(id==null || id.getSObjectType()!=Account.SObjectType) throw new FieldSalesException('Invalid account record.'); return [SELECT Id,Name,BillingStreet,BillingCity,BillingState,BillingPostalCode,BillingCountry,BillingLatitude,BillingLongitude,BillingGeocodeAccuracy FROM Account WHERE Id=:id WITH USER_MODE LIMIT 1]; }
    private static String formatBillingAddress(Account account) {
        List<String> parts = new List<String>();
        for (String part : new List<String>{account.BillingStreet, account.BillingCity, account.BillingState, account.BillingPostalCode, account.BillingCountry}) if (String.isNotBlank(part)) parts.add(part.trim());
        return String.join(parts, ', ').abbreviate(255);
    }
    private static Check_In__c findOpen(Id userId) { List<Check_In__c> rows=[SELECT Id FROM Check_In__c WHERE Salesperson__c=:userId AND Status__c=:LeadCheckInController.STATUS_IN_PROGRESS LIMIT 1]; return rows.isEmpty()?null:query(rows[0].Id); }
    private static Check_In__c query(Id id) { return [SELECT Id,Name,Status__c,Lead__c,Lead__r.Name,Account__c,Account__r.Name,Salesperson__c,Check_In_Time__c,Check_Out_Time__c,Device_Check_In_Latitude__c,Device_Check_In_Longitude__c,Device_Check_Out_Latitude__c,Device_Check_Out_Longitude__c,Check_In_Address__c,Check_Out_Address__c,Distance_Travelled_Km__c,Rate_Per_Km__c,Travel_Expense__c FROM Check_In__c WHERE Id=:id LIMIT 1]; }
    private static String visitName(Check_In__c v) { return v.Lead__r!=null?v.Lead__r.Name:v.Account__r.Name; }
    private static LeadCheckInController.CheckInResponse response(Check_In__c v) { LeadCheckInController.CheckInResponse r=new LeadCheckInController.CheckInResponse();r.checkInId=v.Id;r.checkInName=v.Name;r.leadId=v.Account__c!=null?v.Account__c:v.Lead__c;r.leadName=visitName(v);r.status=v.Status__c;r.checkInTime=v.Check_In_Time__c;r.checkOutTime=v.Check_Out_Time__c;r.checkInLatitude=v.Device_Check_In_Latitude__c;r.checkInLongitude=v.Device_Check_In_Longitude__c;r.checkInAddress=v.Check_In_Address__c;r.checkOutLatitude=v.Device_Check_Out_Latitude__c;r.checkOutLongitude=v.Device_Check_Out_Longitude__c;r.checkOutAddress=v.Check_Out_Address__c;r.distanceKm=v.Distance_Travelled_Km__c==null?0:v.Distance_Travelled_Km__c;r.ratePerKm=v.Rate_Per_Km__c;r.expense=v.Travel_Expense__c==null?0:v.Travel_Expense__c;return r; }
    /** Salespeople cannot normally update their own User fields, so this state update is deliberately system mode. */
    private static void sync(Id id, Id leadId, Id accountId) {
        Database.update(
            new User(Id=id, Open_Check_In_Lead__c=leadId==null?null:String.valueOf(leadId), Open_Check_In_Account__c=accountId==null?null:String.valueOf(accountId)),
            AccessLevel.SYSTEM_MODE
        );
    }
    private static AuraHandledException handled(Exception e) { AuraHandledException x=new AuraHandledException(e instanceof FieldSalesException?e.getMessage():'Something went wrong. Please try again.');x.setMessage(e instanceof FieldSalesException?e.getMessage():'Something went wrong. Please try again.');return x; }
}