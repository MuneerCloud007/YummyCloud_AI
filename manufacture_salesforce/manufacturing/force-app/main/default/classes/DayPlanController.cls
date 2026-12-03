/**
 * Backend of the New Day Plan modal (c-day-plan-new) and the Day Plan record page
 * (c-day-plan-visits table, c-day-plan-map map).
 *
 * getPlanVisits: the plan's Account / Lead visits with addresses, for the table and map.
 * getVisitOption: name / detail / address of an Account or Lead picked in the modal.
 * getAddableOptions / addVisits: the Add Visits window on the record page (c-day-plan-add-visits).
 * createPlan: saves the plan and one Day Plan Visit per picked Account or Lead,
 * in the picked order, all or nothing. Runs in user mode, so the user's own
 * access and every validation rule apply.
 */
public with sharing class DayPlanController {
    public class VisitOption {
        @AuraEnabled
        public Id recordId;
        @AuraEnabled
        public String objectApiName;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String detail;
    }

    /** One row of the Day Plan tab: the visited Account / Lead and its address. */
    public class PlanVisit {
        @AuraEnabled
        public Integer serialNumber;
        @AuraEnabled
        public Id visitId;
        @AuraEnabled
        public Id recordId;
        @AuraEnabled
        public String objectApiName;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String detail;
        @AuraEnabled
        public String street;
        @AuraEnabled
        public String city;
        @AuraEnabled
        public String state;
        @AuraEnabled
        public String postalCode;
        @AuraEnabled
        public String country;
        @AuraEnabled
        public Decimal latitude;
        @AuraEnabled
        public Decimal longitude;
        /** Salesforce geocode accuracy of the coordinates (Exact, Zip, City...), for the map. */
        @AuraEnabled
        public String geocodeAccuracy;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public String address;
        /** OpenStreetMap link: the point when coordinates are known, else an address search. */
        @AuraEnabled
        public String mapsUrl;
    }

    /**
     * Visits of a day plan in visit order, for the visits table (c-day-plan-visits) and the
     * OpenStreetMap map (c-day-plan-map).
     * Account: the Billing Address (geocoded by AccountGeocodeBatch). Same as Visit_Address__c.
     * Lead: the lead address. Coordinates are passed when the record has them.
     */
    @AuraEnabled(cacheable=true)
    public static List<PlanVisit> getPlanVisits(Id planId) {
        List<PlanVisit> rows = new List<PlanVisit>();
        for (Day_Plan_Visit__c visit : [
            SELECT
                Id,
                Status__c,
                Account__c,
                Account__r.Name,
                Account__r.BillingStreet,
                Account__r.BillingCity,
                Account__r.BillingState,
                Account__r.BillingPostalCode,
                Account__r.BillingCountry,
                Account__r.BillingLatitude,
                Account__r.BillingLongitude,
                Account__r.BillingGeocodeAccuracy,
                Lead__c,
                Lead__r.Name,
                Lead__r.Company,
                Lead__r.Street,
                Lead__r.City,
                Lead__r.State,
                Lead__r.PostalCode,
                Lead__r.Country,
                Lead__r.Latitude,
                Lead__r.Longitude,
                Lead__r.GeocodeAccuracy
            FROM Day_Plan_Visit__c
            WHERE Day_Plan__c = :planId
            WITH USER_MODE
            ORDER BY Sequence__c ASC NULLS LAST, Name ASC
        ]) {
            PlanVisit row = new PlanVisit();
            row.visitId = visit.Id;
            row.status = visit.Status__c;
            if (visit.Account__c != null) {
                Account acc = visit.Account__r;
                row.recordId = visit.Account__c;
                row.objectApiName = 'Account';
                row.name = acc.Name;
                row.street = acc.BillingStreet;
                row.city = acc.BillingCity;
                row.state = acc.BillingState;
                row.postalCode = acc.BillingPostalCode;
                row.country = acc.BillingCountry;
                row.latitude = acc.BillingLatitude;
                row.longitude = acc.BillingLongitude;
                row.geocodeAccuracy = acc.BillingGeocodeAccuracy;
            } else if (visit.Lead__c != null) {
                Lead lead = visit.Lead__r;
                row.recordId = visit.Lead__c;
                row.objectApiName = 'Lead';
                row.name = lead.Name;
                row.detail = lead.Company;
                row.street = lead.Street;
                row.city = lead.City;
                row.state = lead.State;
                row.postalCode = lead.PostalCode;
                row.country = lead.Country;
                row.latitude = lead.Latitude;
                row.longitude = lead.Longitude;
                row.geocodeAccuracy = lead.GeocodeAccuracy;
            } else {
                // The Account / Lead was deleted after the visit was planned.
                continue;
            }
            row.serialNumber = rows.size() + 1;
            row.address = joinNonBlank(
                new List<String>{ row.street, row.city, joinNonBlank(new List<String>{ row.state, row.postalCode }, ' '), row.country },
                ', '
            );
            row.mapsUrl = mapsUrl(row);
            rows.add(row);
        }
        return rows;
    }

    /**
     * Google Maps link for the address (opens the app on phones). The written address is
     * searched first; the stored point is used when there is no address text.
     * The map on the page itself stays OpenStreetMap.
     */
    private static String mapsUrl(PlanVisit row) {
        String query;
        if (String.isNotBlank(row.address)) {
            query = row.address;
        } else if (row.latitude != null && row.longitude != null) {
            query = String.valueOf(row.latitude) + ',' + String.valueOf(row.longitude);
        } else {
            return null;
        }
        return 'https://www.google.com/maps/search/?api=1&query=' + EncodingUtil.urlEncode(query, 'UTF-8');
    }

    @AuraEnabled(cacheable=true)
    public static VisitOption getVisitOption(Id recordId) {
        VisitOption option = new VisitOption();
        option.recordId = recordId;
        SObjectType type = recordId?.getSObjectType();
        if (type == Account.SObjectType) {
            Account acc = [
                SELECT Name, BillingCity
                FROM Account
                WHERE Id = :recordId
                WITH USER_MODE
            ];
            option.objectApiName = 'Account';
            option.name = acc.Name;
            option.detail = acc.BillingCity;
        } else if (type == Lead.SObjectType) {
            Lead lead = [SELECT Name, Company, City FROM Lead WHERE Id = :recordId WITH USER_MODE];
            option.objectApiName = 'Lead';
            option.name = lead.Name;
            option.detail = joinNonBlank(new List<String>{ lead.Company, lead.City }, ' · ');
        } else {
            throw error('Only Accounts and Leads can be added to a day plan.');
        }
        return option;
    }

    @AuraEnabled
    public static Id createPlan(Date planDate, Id assignedToId, List<Id> visitRecordIds) {
        if (planDate == null) {
            throw error('Choose a plan date.');
        }
        List<Id> recordIds = new List<Id>();
        for (Id recordId : visitRecordIds == null ? new List<Id>() : visitRecordIds) {
            if (recordId != null && !recordIds.contains(recordId)) {
                recordIds.add(recordId);
            }
        }
        if (recordIds.isEmpty()) {
            throw error('Add at least one Account or Lead to the plan.');
        }

        Create_Day_Plan__c plan = new Create_Day_Plan__c(Plan_Date__c = planDate, Assigned_To__c = assignedToId);
        List<Day_Plan_Visit__c> visits = new List<Day_Plan_Visit__c>();
        Savepoint sp = Database.setSavepoint();
        try {
            Database.insert(plan, AccessLevel.USER_MODE);
            for (Id recordId : recordIds) {
                visits.add(newVisit(plan.Id, recordId));
            }
            // Saved in the picked order, so the trigger numbers them 1, 2, 3... in that order.
            Database.insert(visits, AccessLevel.USER_MODE);
        } catch (DmlException e) {
            Database.rollback(sp);
            throw error(e.getDmlMessage(0));
        } catch (AuraHandledException e) {
            Database.rollback(sp);
            throw e;
        }
        return plan.Id;
    }

    /** One check-in of the plan's user on the plan date, in the shape c-field-sales-leaflet-map draws as a stop. */
    public class PlanCheckIn {
        @AuraEnabled
        public Integer sequence;
        @AuraEnabled
        public Id checkInId;
        @AuraEnabled
        public String checkInName;
        @AuraEnabled
        public String objectApiName;
        @AuraEnabled
        public Id customerId;
        @AuraEnabled
        public String customerName;
        @AuraEnabled
        public Datetime checkInTime;
        @AuraEnabled
        public Datetime checkOutTime;
        @AuraEnabled
        public Decimal checkInLatitude;
        @AuraEnabled
        public Decimal checkInLongitude;
        @AuraEnabled
        public String checkInAddress;
        @AuraEnabled
        public Decimal checkOutLatitude;
        @AuraEnabled
        public Decimal checkOutLongitude;
        @AuraEnabled
        public String checkOutAddress;
        @AuraEnabled
        public Decimal distanceKm;
        @AuraEnabled
        public Decimal expense;
        @AuraEnabled
        public String travelNote;
        /** The Account's Billing Address / the Lead address, for the house marker. */
        @AuraEnabled
        public String customerAddress;
        @AuraEnabled
        public Decimal customerLatitude;
        @AuraEnabled
        public Decimal customerLongitude;
        @AuraEnabled
        public String customerGeocodeAccuracy;
    }

    /**
     * Today Check-Ins tab: every check-in of the plan's Assigned To user on the plan
     * date, planned or not, in time order. The plan is read with the viewer's access;
     * the check-ins (a private object) are read in system mode, limited to that user and date.
     */
    @AuraEnabled(cacheable=true)
    public static List<PlanCheckIn> getPlanCheckIns(Id planId) {
        List<Create_Day_Plan__c> plans = [
            SELECT Assigned_To__c, Plan_Date__c
            FROM Create_Day_Plan__c
            WHERE Id = :planId
            WITH USER_MODE
        ];
        List<PlanCheckIn> rows = new List<PlanCheckIn>();
        if (plans.isEmpty() || plans[0].Assigned_To__c == null || plans[0].Plan_Date__c == null) {
            return rows;
        }
        for (Check_In__c checkIn : new CheckInReader().forUserOnDate(plans[0].Assigned_To__c, plans[0].Plan_Date__c)) {
            PlanCheckIn row = new PlanCheckIn();
            row.sequence = rows.size() + 1;
            row.checkInId = checkIn.Id;
            row.checkInName = checkIn.Name;
            row.checkInTime = checkIn.Check_In_Time__c;
            row.checkOutTime = checkIn.Check_Out_Time__c;
            row.checkInLatitude = checkIn.Device_Check_In_Latitude__c;
            row.checkInLongitude = checkIn.Device_Check_In_Longitude__c;
            row.checkInAddress = checkIn.Check_In_Address__c;
            row.checkOutLatitude = checkIn.Device_Check_Out_Latitude__c;
            row.checkOutLongitude = checkIn.Device_Check_Out_Longitude__c;
            row.checkOutAddress = checkIn.Check_Out_Address__c;
            row.distanceKm = checkIn.Distance_Travelled_Km__c;
            row.expense = checkIn.Travel_Expense__c;
            row.travelNote = checkIn.TravelNote__c;
            if (checkIn.Account__c != null) {
                Account acc = checkIn.Account__r;
                row.objectApiName = 'Account';
                row.customerId = checkIn.Account__c;
                row.customerName = acc.Name;
                row.customerAddress = joinNonBlank(
                    new List<String>{
                        acc.BillingStreet,
                        acc.BillingCity,
                        joinNonBlank(new List<String>{ acc.BillingState, acc.BillingPostalCode }, ' '),
                        acc.BillingCountry
                    },
                    ', '
                );
                row.customerLatitude = acc.BillingLatitude;
                row.customerLongitude = acc.BillingLongitude;
                row.customerGeocodeAccuracy = acc.BillingGeocodeAccuracy;
            } else if (checkIn.Lead__c != null) {
                Lead lead = checkIn.Lead__r;
                row.objectApiName = 'Lead';
                row.customerId = checkIn.Lead__c;
                row.customerName = lead.Name;
                row.customerAddress = joinNonBlank(
                    new List<String>{ lead.Street, lead.City, joinNonBlank(new List<String>{ lead.State, lead.PostalCode }, ' '), lead.Country },
                    ', '
                );
                row.customerLatitude = lead.Latitude;
                row.customerLongitude = lead.Longitude;
                row.customerGeocodeAccuracy = lead.GeocodeAccuracy;
            }
            rows.add(row);
        }
        return rows;
    }

    /**
     * Check-ins are private records of the salesperson. The Today Check-Ins tab shows
     * those of the plan's Assigned To user to anyone who can open the plan, so this one
     * read ignores sharing; it only returns that user's check-ins on that date.
     */
    private without sharing class CheckInReader {
        private List<Check_In__c> forUserOnDate(Id userId, Date day) {
            return [
                SELECT
                    Id,
                    Name,
                    Check_In_Time__c,
                    Check_Out_Time__c,
                    Device_Check_In_Latitude__c,
                    Device_Check_In_Longitude__c,
                    Check_In_Address__c,
                    Device_Check_Out_Latitude__c,
                    Device_Check_Out_Longitude__c,
                    Check_Out_Address__c,
                    Distance_Travelled_Km__c,
                    Travel_Expense__c,
                    TravelNote__c,
                    Account__c,
                    Account__r.Name,
                    Account__r.BillingStreet,
                    Account__r.BillingCity,
                    Account__r.BillingState,
                    Account__r.BillingPostalCode,
                    Account__r.BillingCountry,
                    Account__r.BillingLatitude,
                    Account__r.BillingLongitude,
                    Account__r.BillingGeocodeAccuracy,
                    Lead__c,
                    Lead__r.Name,
                    Lead__r.Street,
                    Lead__r.City,
                    Lead__r.State,
                    Lead__r.PostalCode,
                    Lead__r.Country,
                    Lead__r.Latitude,
                    Lead__r.Longitude,
                    Lead__r.GeocodeAccuracy
                FROM Check_In__c
                WHERE
                    Salesperson__c = :userId
                    AND Check_In_Date__c = :day
                    AND Status__c != 'Cancelled'
                WITH SYSTEM_MODE
                ORDER BY Check_In_Time__c ASC NULLS LAST, Name ASC
            ];
        }
    }

    /** Most records listed per object in the Add Visits window (alphabetical). */
    private static final Integer ADDABLE_LIMIT = 1000;

    /**
     * Accounts and open Leads that are not in the plan yet, for the Add Visits window
     * (c-day-plan-add-visits). Not cacheable: the list must be fresh each time it opens.
     */
    @AuraEnabled
    public static List<VisitOption> getAddableOptions(Id planId) {
        Set<Id> inPlan = recordIdsInPlan(planId);
        List<VisitOption> options = new List<VisitOption>();
        for (Account acc : [
            SELECT Id, Name, BillingCity, BillingState, BillingCountry
            FROM Account
            WHERE Id NOT IN :inPlan
            WITH USER_MODE
            ORDER BY Name
            LIMIT :ADDABLE_LIMIT
        ]) {
            VisitOption option = new VisitOption();
            option.recordId = acc.Id;
            option.objectApiName = 'Account';
            option.name = acc.Name;
            option.detail = joinNonBlank(new List<String>{ acc.BillingCity, acc.BillingState, acc.BillingCountry }, ', ');
            options.add(option);
        }
        for (Lead lead : [
            SELECT Id, Name, Company, City
            FROM Lead
            WHERE IsConverted = FALSE AND Id NOT IN :inPlan
            WITH USER_MODE
            ORDER BY Name
            LIMIT :ADDABLE_LIMIT
        ]) {
            VisitOption option = new VisitOption();
            option.recordId = lead.Id;
            option.objectApiName = 'Lead';
            option.name = lead.Name;
            option.detail = joinNonBlank(new List<String>{ lead.Company, lead.City }, ' · ');
            options.add(option);
        }
        return options;
    }

    /**
     * Adds the ticked Accounts / Leads to an existing plan, after its current visits
     * (the trigger numbers them). Ones already in the plan are skipped. Returns how many were added.
     */
    @AuraEnabled
    public static Integer addVisits(Id planId, List<Id> visitRecordIds) {
        if (planId == null) {
            throw error('The day plan was not found.');
        }
        Set<Id> inPlan = recordIdsInPlan(planId);
        List<Day_Plan_Visit__c> visits = new List<Day_Plan_Visit__c>();
        for (Id recordId : visitRecordIds == null ? new List<Id>() : visitRecordIds) {
            if (recordId != null && inPlan.add(recordId)) {
                visits.add(newVisit(planId, recordId));
            }
        }
        if (visits.isEmpty()) {
            throw error('Select at least one Account or Lead that is not in the plan yet.');
        }
        try {
            Database.insert(visits, AccessLevel.USER_MODE);
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        }
        return visits.size();
    }

    /**
     * Removes one visit from its plan (the ✕ in Today's Visits). Only the Day Plan Visit row is
     * deleted, never the Account / Lead. Checked again here because the page may be out of date:
     * the visit must still be Pending, the plan not in the past, and it cannot be the last visit.
     */
    /** Today in the user's time zone; tests move it forward to make a plan "past". */
    @TestVisible
    private static Date today = Date.today();

    @AuraEnabled
    public static void removeVisit(Id visitId) {
        List<Day_Plan_Visit__c> found = [
            SELECT Id, Status__c, Day_Plan__c, Day_Plan__r.Plan_Date__c
            FROM Day_Plan_Visit__c
            WHERE Id = :visitId
            WITH USER_MODE
        ];
        if (found.isEmpty()) {
            throw error('This visit was already removed from the plan.');
        }
        Day_Plan_Visit__c visit = found[0];
        if (visit.Status__c != 'Planned') {
            throw error('Only Pending visits can be removed.');
        }
        if (visit.Day_Plan__r.Plan_Date__c != null && visit.Day_Plan__r.Plan_Date__c < today) {
            throw error('Visits cannot be removed from a past plan.');
        }
        Integer visitsInPlan = [SELECT COUNT() FROM Day_Plan_Visit__c WHERE Day_Plan__c = :visit.Day_Plan__c WITH USER_MODE];
        if (visitsInPlan <= 1) {
            throw error('A plan needs at least one visit.');
        }
        try {
            Database.delete(visit, AccessLevel.USER_MODE);
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        }
    }

    private static Set<Id> recordIdsInPlan(Id planId) {
        Set<Id> ids = new Set<Id>();
        for (Day_Plan_Visit__c visit : [
            SELECT Account__c, Lead__c
            FROM Day_Plan_Visit__c
            WHERE Day_Plan__c = :planId
            WITH USER_MODE
        ]) {
            if (visit.Account__c != null) {
                ids.add(visit.Account__c);
            }
            if (visit.Lead__c != null) {
                ids.add(visit.Lead__c);
            }
        }
        return ids;
    }

    private static Day_Plan_Visit__c newVisit(Id planId, Id recordId) {
        Day_Plan_Visit__c visit = new Day_Plan_Visit__c(Day_Plan__c = planId);
        SObjectType type = recordId.getSObjectType();
        if (type == Account.SObjectType) {
            visit.Account__c = recordId;
        } else if (type == Lead.SObjectType) {
            visit.Lead__c = recordId;
        } else {
            throw error('Only Accounts and Leads can be added to a day plan.');
        }
        return visit;
    }

    private static String joinNonBlank(List<String> parts, String separator) {
        List<String> kept = new List<String>();
        for (String part : parts) {
            if (String.isNotBlank(part)) {
                kept.add(part);
            }
        }
        return String.join(kept, separator);
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}