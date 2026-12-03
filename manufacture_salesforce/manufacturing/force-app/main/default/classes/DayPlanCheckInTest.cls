@IsTest
private class DayPlanCheckInTest {
    @TestSetup
    static void setup() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        Id permissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Day_Plan_User' LIMIT 1].Id;
        String unique = 'dpchk' + String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User planner = new User(
            Alias = 'dpchk',
            Email = unique + '@example.com',
            Username = unique + '@example.com.test',
            LastName = 'dpchk',
            ProfileId = p.Id,
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = UserInfo.getTimeZone().getID()
        );
        insert planner;
        insert new PermissionSetAssignment(AssigneeId = planner.Id, PermissionSetId = permissionSetId);

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new List<Account>{
                new Account(Name = 'Planned Account', BillingCity = 'Pune', BillingLatitude = 18.52, BillingLongitude = 73.85),
                new Account(Name = 'Unplanned Account', BillingCity = 'Mumbai')
            };
            insert new Lead(LastName = 'Planned Lead', Company = 'Lead Co', City = 'Delhi');
        }
        System.runAs(planner) {
            DayPlanController.createPlan(Date.today(), null, new List<Id>{ accountId('Planned Account'), leadId() });
        }
    }

    private static User planner() {
        return [SELECT Id FROM User WHERE LastName = 'dpchk' LIMIT 1];
    }

    private static Id accountId(String name) {
        return [SELECT Id FROM Account WHERE Name = :name LIMIT 1].Id;
    }

    private static Id leadId() {
        return [SELECT Id FROM Lead WHERE LastName = 'Planned Lead' LIMIT 1].Id;
    }

    private static Id planId() {
        return [SELECT Id FROM Create_Day_Plan__c LIMIT 1].Id;
    }

    private static Map<Id, String> visitStatusByRecord() {
        Map<Id, String> statuses = new Map<Id, String>();
        for (Day_Plan_Visit__c visit : [SELECT Account__c, Lead__c, Status__c FROM Day_Plan_Visit__c]) {
            statuses.put(visit.Account__c != null ? visit.Account__c : visit.Lead__c, visit.Status__c);
        }
        return statuses;
    }

    private static Check_In__c checkIn(Id userId, Id accountId, Datetime at) {
        return new Check_In__c(
            Account__c = accountId,
            Salesperson__c = userId,
            Status__c = 'In Progress',
            Check_In_Date__c = Date.today(),
            Check_In_Time__c = at,
            Device_Check_In_Latitude__c = 18.5,
            Device_Check_In_Longitude__c = 73.8,
            Check_In_Address__c = 'Near the shop'
        );
    }

    private static void checkOut(Check_In__c visit) {
        update new Check_In__c(
            Id = visit.Id,
            Status__c = 'Completed',
            Check_Out_Time__c = visit.Check_In_Time__c.addMinutes(30),
            Device_Check_Out_Latitude__c = 18.51,
            Device_Check_Out_Longitude__c = 73.81,
            Distance_Travelled_Km__c = 4.2
        );
    }

    @IsTest
    static void checkInAndCheckOutCompletesThePlannedVisit() {
        Check_In__c visit = checkIn(planner().Id, accountId('Planned Account'), Datetime.now());
        insert visit;
        // Checked in only: still pending.
        Assert.areEqual('Planned', visitStatusByRecord().get(accountId('Planned Account')));

        checkOut(visit);
        Map<Id, String> statuses = visitStatusByRecord();
        Assert.areEqual('Visited', statuses.get(accountId('Planned Account')));
        Assert.areEqual('Planned', statuses.get(leadId()), 'The lead was not visited');
        Assert.areEqual(1, [SELECT Visits_Completed__c FROM Create_Day_Plan__c].Visits_Completed__c);
    }

    @IsTest
    static void unplannedPlacesAndOtherUsersChangeNothing() {
        Check_In__c unplanned = checkIn(planner().Id, accountId('Unplanned Account'), Datetime.now());
        Check_In__c otherUser = checkIn(UserInfo.getUserId(), accountId('Planned Account'), Datetime.now());
        insert new List<Check_In__c>{ unplanned, otherUser };
        checkOut(unplanned);
        checkOut(otherUser);
        Assert.areEqual('Planned', visitStatusByRecord().get(accountId('Planned Account')));
    }

    @IsTest
    static void todayCheckInsListsEveryCheckInOfThePlanUserInTimeOrder() {
        Datetime morning = Datetime.now().addHours(-3);
        Check_In__c later = checkIn(planner().Id, accountId('Unplanned Account'), morning.addHours(1));
        Check_In__c first = checkIn(planner().Id, accountId('Planned Account'), morning);
        Check_In__c otherUser = checkIn(UserInfo.getUserId(), accountId('Planned Account'), morning);
        insert new List<Check_In__c>{ later, first, otherUser };
        checkOut(first);

        List<DayPlanController.PlanCheckIn> rows;
        System.runAs(planner()) {
            rows = DayPlanController.getPlanCheckIns(planId());
        }
        Assert.areEqual(2, rows.size(), 'Only the plan user\'s check-ins, planned or not');
        Assert.areEqual(1, rows[0].sequence);
        Assert.areEqual(accountId('Planned Account'), rows[0].customerId);
        Assert.areEqual('Account', rows[0].objectApiName);
        Assert.areEqual(18.52, rows[0].customerLatitude);
        Assert.areEqual(4.2, rows[0].distanceKm);
        Assert.isNotNull(rows[0].checkOutTime);
        Assert.areEqual(accountId('Unplanned Account'), rows[1].customerId);
        Assert.isNull(rows[1].checkOutTime);
    }

    @IsTest
    static void planMadeAfterTheCheckInsStartsWithThoseVisitsCompleted() {
        delete [SELECT Id FROM Create_Day_Plan__c];
        Datetime morning = Datetime.now().addHours(-3);
        Check_In__c doneToday = checkIn(planner().Id, accountId('Planned Account'), morning);
        Check_In__c leadYesterday = checkIn(planner().Id, null, morning.addDays(-1));
        leadYesterday.Lead__c = leadId();
        leadYesterday.Check_In_Date__c = Date.today().addDays(-1);
        Check_In__c notCheckedOut = checkIn(planner().Id, accountId('Unplanned Account'), morning);
        Check_In__c otherUser = checkIn(UserInfo.getUserId(), accountId('Unplanned Account'), morning);
        insert new List<Check_In__c>{ doneToday, leadYesterday, notCheckedOut, otherUser };
        checkOut(doneToday);
        checkOut(leadYesterday);
        checkOut(otherUser);

        System.runAs(planner()) {
            DayPlanController.createPlan(
                Date.today(),
                null,
                new List<Id>{ accountId('Planned Account'), leadId(), accountId('Unplanned Account') }
            );
        }
        Map<Id, String> statuses = visitStatusByRecord();
        Assert.areEqual('Visited', statuses.get(accountId('Planned Account')), 'Checked in and out today');
        Assert.areEqual('Planned', statuses.get(leadId()), 'Yesterday does not count');
        Assert.areEqual('Planned', statuses.get(accountId('Unplanned Account')), 'Not checked out / other user');
        Assert.areEqual(1, [SELECT Visits_Completed__c FROM Create_Day_Plan__c].Visits_Completed__c);
    }

    @IsTest
    static void visitAddedAfterTheCheckInIsCompleted() {
        Check_In__c visit = checkIn(planner().Id, accountId('Unplanned Account'), Datetime.now().addHours(-1));
        insert visit;
        checkOut(visit);

        System.runAs(planner()) {
            DayPlanController.addVisits(planId(), new List<Id>{ accountId('Unplanned Account') });
        }
        Map<Id, String> statuses = visitStatusByRecord();
        Assert.areEqual('Visited', statuses.get(accountId('Unplanned Account')));
        Assert.areEqual('Planned', statuses.get(accountId('Planned Account')));
    }

    @IsTest
    static void changingPlanDateOrUserChecksTheVisitsAgain() {
        Check_In__c plannerVisit = checkIn(planner().Id, accountId('Planned Account'), Datetime.now().addHours(-2));
        Check_In__c adminVisit = checkIn(UserInfo.getUserId(), null, Datetime.now().addHours(-1));
        adminVisit.Lead__c = leadId();
        insert new List<Check_In__c>{ plannerVisit, adminVisit };
        checkOut(plannerVisit);
        checkOut(adminVisit);
        Create_Day_Plan__c plan = new Create_Day_Plan__c(Id = planId());
        Assert.areEqual('Visited', visitStatusByRecord().get(accountId('Planned Account')));

        // Moved to tomorrow: today's check-in no longer counts.
        plan.Plan_Date__c = Date.today().addDays(1);
        update plan;
        Assert.areEqual('Planned', visitStatusByRecord().get(accountId('Planned Account')));

        // Back to today: completed again.
        plan.Plan_Date__c = Date.today();
        update plan;
        Assert.areEqual('Visited', visitStatusByRecord().get(accountId('Planned Account')));

        // Given to another user: only that user's check-ins count.
        plan.Assigned_To__c = UserInfo.getUserId();
        update plan;
        Map<Id, String> statuses = visitStatusByRecord();
        Assert.areEqual('Planned', statuses.get(accountId('Planned Account')));
        Assert.areEqual('Visited', statuses.get(leadId()));
        Assert.areEqual(1, [SELECT Visits_Completed__c FROM Create_Day_Plan__c].Visits_Completed__c);
    }

    @IsTest
    static void oneTimeFillCompletesVisitsFromEarlierCheckIns() {
        Check_In__c visit = checkIn(planner().Id, accountId('Planned Account'), Datetime.now());
        insert visit;
        checkOut(visit);
        update new Day_Plan_Visit__c(
            Id = [SELECT Id FROM Day_Plan_Visit__c WHERE Account__c = :accountId('Planned Account')].Id,
            Status__c = 'Planned'
        );

        Assert.areEqual(1, DayPlanCheckInTriggerHandler.completeFromRecentCheckIns());
        Assert.areEqual('Visited', visitStatusByRecord().get(accountId('Planned Account')));
    }
}