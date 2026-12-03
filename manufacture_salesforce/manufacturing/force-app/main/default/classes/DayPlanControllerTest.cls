@IsTest
private class DayPlanControllerTest {
    @TestSetup
    static void setup() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        Id permissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Day_Plan_User' LIMIT 1].Id;
        String unique = 'dpctrl' + String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User planner = new User(
            Alias = 'dpctrl',
            Email = unique + '@example.com',
            Username = unique + '@example.com.test',
            LastName = 'dpctrl',
            ProfileId = p.Id,
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = UserInfo.getTimeZone().getID()
        );
        insert planner;
        insert new PermissionSetAssignment(AssigneeId = planner.Id, PermissionSetId = permissionSetId);

        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new Account(Name = 'Ctrl Account', BillingCity = 'Pune', BillingLatitude = 18.52, BillingLongitude = 73.85);
            // Shipping is ignored: accounts are mapped by their Billing Address.
            insert new Account(Name = 'Billing Account', BillingStreet = '5 Park Street', BillingCity = 'Kolkata', ShippingCity = 'Mumbai');
            insert new Lead(LastName = 'Ctrl Lead', Company = 'Ctrl Co', City = 'Delhi');
        }
    }

    private static User planner() {
        return [SELECT Id FROM User WHERE LastName = 'dpctrl' LIMIT 1];
    }

    private static Id accountId() {
        return [SELECT Id FROM Account WHERE Name = 'Ctrl Account' LIMIT 1].Id;
    }

    private static Id leadId() {
        return [SELECT Id FROM Lead WHERE LastName = 'Ctrl Lead' LIMIT 1].Id;
    }

    private static String errorOf(Date planDate, Id assignedToId, List<Id> recordIds) {
        try {
            DayPlanController.createPlan(planDate, assignedToId, recordIds);
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
        return null;
    }

    @IsTest
    static void createsPendingPlanWithVisitsInPickedOrder() {
        User planner = planner();
        Id planId;
        System.runAs(planner) {
            // Duplicate pick is ignored.
            planId = DayPlanController.createPlan(Date.today(), null, new List<Id>{ leadId(), accountId(), leadId() });
        }
        Create_Day_Plan__c plan = [
            SELECT Assigned_To__c, Status__c, Total_Visits__c
            FROM Create_Day_Plan__c
            WHERE Id = :planId
            WITH SYSTEM_MODE
        ];
        Assert.areEqual(planner.Id, plan.Assigned_To__c);
        Assert.areEqual('Pending', plan.Status__c);
        Assert.areEqual(2, plan.Total_Visits__c);

        List<Day_Plan_Visit__c> visits = [
            SELECT Lead__c, Account__c, Sequence__c
            FROM Day_Plan_Visit__c
            WHERE Day_Plan__c = :planId
            WITH SYSTEM_MODE
            ORDER BY Sequence__c
        ];
        Assert.areEqual(leadId(), visits[0].Lead__c);
        Assert.areEqual(accountId(), visits[1].Account__c);
    }

    @IsTest
    static void canCreatePlanForAnotherUser() {
        User other = new User(Id = UserInfo.getUserId());
        Id planId;
        System.runAs(planner()) {
            planId = DayPlanController.createPlan(Date.today().addDays(3), other.Id, new List<Id>{ accountId() });
        }
        Assert.areEqual(
            other.Id,
            [SELECT Assigned_To__c FROM Create_Day_Plan__c WHERE Id = :planId WITH SYSTEM_MODE].Assigned_To__c
        );
    }

    @IsTest
    static void reportsReadableErrors() {
        System.runAs(planner()) {
            Assert.areEqual('Choose a plan date.', errorOf(null, null, new List<Id>{ accountId() }));
            Assert.areEqual('Add at least one Account or Lead to the plan.', errorOf(Date.today(), null, new List<Id>()));
            Assert.isTrue(
                errorOf(Date.today().addDays(-1), null, new List<Id>{ accountId() }).contains('past date'),
                'Past date should be rejected'
            );

            DayPlanController.createPlan(Date.today(), null, new List<Id>{ accountId() });
            Assert.isTrue(
                errorOf(Date.today(), null, new List<Id>{ leadId() }).contains('Only one plan per user per day'),
                'Second plan on the same day should be rejected'
            );
        }
    }

    @IsTest
    static void rollsBackPlanWhenAVisitIsInvalid() {
        System.runAs(planner()) {
            String message = errorOf(Date.today().addDays(5), null, new List<Id>{ accountId(), UserInfo.getUserId() });
            Assert.areEqual('Only Accounts and Leads can be added to a day plan.', message);
        }
        Assert.areEqual(0, [SELECT COUNT() FROM Create_Day_Plan__c WITH SYSTEM_MODE]);
    }

    @IsTest
    static void describesPickedAccountsAndLeads() {
        System.runAs(planner()) {
            DayPlanController.VisitOption account = DayPlanController.getVisitOption(accountId());
            Assert.areEqual('Account', account.objectApiName);
            Assert.areEqual('Ctrl Account', account.name);
            Assert.areEqual('Pune', account.detail);

            DayPlanController.VisitOption lead = DayPlanController.getVisitOption(leadId());
            Assert.areEqual('Lead', lead.objectApiName);
            Assert.areEqual('Ctrl Co · Delhi', lead.detail);

            try {
                DayPlanController.getVisitOption(UserInfo.getUserId());
                Assert.fail('Users cannot be visits');
            } catch (AuraHandledException e) {
                Assert.areEqual('Only Accounts and Leads can be added to a day plan.', e.getMessage());
            }
        }
    }

    @IsTest
    static void addVisitsWindowHidesWhatIsAlreadyInThePlan() {
        Id billingAccountId = [SELECT Id FROM Account WHERE Name = 'Billing Account' LIMIT 1].Id;
        System.runAs(planner()) {
            Id planId = DayPlanController.createPlan(Date.today(), null, new List<Id>{ accountId() });

            Set<Id> listed = new Set<Id>();
            for (DayPlanController.VisitOption option : DayPlanController.getAddableOptions(planId)) {
                listed.add(option.recordId);
                if (option.recordId == billingAccountId) {
                    Assert.areEqual('Account', option.objectApiName);
                    Assert.areEqual('Kolkata', option.detail);
                }
            }
            Assert.isFalse(listed.contains(accountId()), 'Account already in the plan must not be listed');
            Assert.isTrue(listed.contains(billingAccountId));
            Assert.isTrue(listed.contains(leadId()));

            // The one already in the plan and the repeated pick are skipped.
            Integer added = DayPlanController.addVisits(planId, new List<Id>{ leadId(), accountId(), billingAccountId, leadId() });
            Assert.areEqual(2, added);

            List<DayPlanController.PlanVisit> rows = DayPlanController.getPlanVisits(planId);
            Assert.areEqual(3, rows.size());
            Assert.areEqual(accountId(), rows[0].recordId);
            Assert.areEqual(leadId(), rows[1].recordId);
            Assert.areEqual(billingAccountId, rows[2].recordId);

            try {
                DayPlanController.addVisits(planId, new List<Id>{ accountId() });
                Assert.fail('Nothing new to add');
            } catch (AuraHandledException e) {
                Assert.areEqual('Select at least one Account or Lead that is not in the plan yet.', e.getMessage());
            }
            try {
                DayPlanController.addVisits(planId, new List<Id>{ UserInfo.getUserId() });
                Assert.fail('Users cannot be visits');
            } catch (AuraHandledException e) {
                Assert.areEqual('Only Accounts and Leads can be added to a day plan.', e.getMessage());
            }
        }
    }

    private static String removeErrorOf(Id visitId) {
        try {
            DayPlanController.removeVisit(visitId);
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
        return null;
    }

    @IsTest
    static void removesOnlyPendingVisitsAndKeepsTheLastOne() {
        Id billingAccountId = [SELECT Id FROM Account WHERE Name = 'Billing Account' LIMIT 1].Id;
        System.runAs(planner()) {
            Id planId = DayPlanController.createPlan(Date.today(), null, new List<Id>{ accountId(), leadId(), billingAccountId });
            List<DayPlanController.PlanVisit> rows = DayPlanController.getPlanVisits(planId);

            // Completed visit cannot be removed.
            update new Day_Plan_Visit__c(Id = rows[0].visitId, Status__c = 'Visited');
            Assert.areEqual('Only Pending visits can be removed.', removeErrorOf(rows[0].visitId));

            // Pending visit is removed; the Lead itself stays.
            Assert.isNull(removeErrorOf(rows[1].visitId));
            Assert.areEqual(2, DayPlanController.getPlanVisits(planId).size());
            Assert.areEqual(1, [SELECT COUNT() FROM Lead WHERE Id = :leadId()]);
            Assert.areEqual('This visit was already removed from the plan.', removeErrorOf(rows[1].visitId));

            // Down to one visit: it is kept.
            Assert.isNull(removeErrorOf(rows[2].visitId));
            update new Day_Plan_Visit__c(Id = rows[0].visitId, Status__c = 'Planned');
            Assert.areEqual('A plan needs at least one visit.', removeErrorOf(rows[0].visitId));
        }
    }

    @IsTest
    static void visitsOfAPastPlanCannotBeRemoved() {
        System.runAs(planner()) {
            Id planId = DayPlanController.createPlan(Date.today(), null, new List<Id>{ accountId(), leadId() });
            Id visitId = DayPlanController.getPlanVisits(planId)[0].visitId;
            // A past date cannot be saved on a plan, so move "today" forward instead.
            DayPlanController.today = Date.today().addDays(1);
            Assert.areEqual('Visits cannot be removed from a past plan.', removeErrorOf(visitId));
        }
    }

    @IsTest
    static void listsPlanVisitsWithAddressesInOrder() {
        Id billingAccountId = [SELECT Id FROM Account WHERE Name = 'Billing Account' LIMIT 1].Id;
        System.runAs(planner()) {
            Id planId = DayPlanController.createPlan(
                Date.today(),
                null,
                new List<Id>{ leadId(), accountId(), billingAccountId }
            );
            List<DayPlanController.PlanVisit> rows = DayPlanController.getPlanVisits(planId);
            Assert.areEqual(3, rows.size());

            Assert.areEqual(1, rows[0].serialNumber);
            Assert.areEqual('Lead', rows[0].objectApiName);
            Assert.areEqual(leadId(), rows[0].recordId);
            Assert.areEqual('Ctrl Co', rows[0].detail);
            Assert.areEqual('Delhi', rows[0].address);
            Assert.areEqual('Planned', rows[0].status);
            // Address links open Google Maps with the written address.
            Assert.areEqual('https://www.google.com/maps/search/?api=1&query=Delhi', rows[0].mapsUrl);

            Assert.areEqual('Account', rows[1].objectApiName);
            Assert.areEqual('Pune', rows[1].city);
            Assert.areEqual('https://www.google.com/maps/search/?api=1&query=Pune', rows[1].mapsUrl);

            // Billing Address only, never Shipping.
            Assert.areEqual('5 Park Street, Kolkata', rows[2].address);
            Assert.areEqual('https://www.google.com/maps/search/?api=1&query=5+Park+Street%2C+Kolkata', rows[2].mapsUrl);
        }
    }
}