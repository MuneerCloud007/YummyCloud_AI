@IsTest
private class DayPlanVisitTriggerHandlerTest {
    @TestSetup
    static void setup() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        Id permissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Day_Plan_User' LIMIT 1].Id;
        String unique = 'dpvisit' + String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User planner = new User(
            Alias = 'dpvisit',
            Email = unique + '@example.com',
            Username = unique + '@example.com.test',
            LastName = 'dpvisit',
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
                new Account(Name = 'Shipping Account', BillingStreet = '12 MG Road', BillingCity = 'Pune', ShippingCity = 'Mumbai'),
                new Account(Name = 'Billing Account', BillingStreet = '5 Park Street', BillingCity = 'Kolkata')
            };
            insert new Lead(LastName = 'Visit Lead', Company = 'Visit Co', Street = '9 Ring Road', City = 'Delhi');
        }
    }

    private static User planner() {
        return [SELECT Id FROM User WHERE LastName = 'dpvisit' LIMIT 1];
    }

    private static Id accountId(String name) {
        return [SELECT Id FROM Account WHERE Name = :name LIMIT 1].Id;
    }

    private static Id leadId() {
        return [SELECT Id FROM Lead WHERE LastName = 'Visit Lead' LIMIT 1].Id;
    }

    private static Create_Day_Plan__c newPlan() {
        Create_Day_Plan__c plan = new Create_Day_Plan__c(Plan_Date__c = Date.today().addDays(1));
        insert plan;
        return plan;
    }

    @IsTest
    static void planHoldsManyAccountAndLeadVisitsInOrder() {
        System.runAs(planner()) {
            Create_Day_Plan__c plan = newPlan();
            insert new List<Day_Plan_Visit__c>{
                new Day_Plan_Visit__c(Day_Plan__c = plan.Id, Account__c = accountId('Shipping Account')),
                new Day_Plan_Visit__c(Day_Plan__c = plan.Id, Lead__c = leadId()),
                new Day_Plan_Visit__c(Day_Plan__c = plan.Id, Account__c = accountId('Billing Account'))
            };
            // Added later: goes to the end.
            insert new Day_Plan_Visit__c(Day_Plan__c = plan.Id, Lead__c = leadId());

            List<Day_Plan_Visit__c> visits = [
                SELECT Sequence__c, Visit_Type__c, Visit_To__c, Visit_Address__c
                FROM Day_Plan_Visit__c
                WHERE Day_Plan__c = :plan.Id
                ORDER BY Sequence__c
            ];
            Assert.areEqual(4, visits.size());
            for (Integer i = 0; i < visits.size(); i++) {
                Assert.areEqual(i + 1, visits[i].Sequence__c.intValue());
            }
            Assert.areEqual('Account', visits[0].Visit_Type__c);
            Assert.isTrue(visits[0].Visit_Address__c.contains('Pune'), visits[0].Visit_Address__c);
            Assert.areEqual('Lead', visits[1].Visit_Type__c);
            Assert.areEqual('Visit Lead (Visit Co)', visits[1].Visit_To__c);
            Assert.isTrue(visits[1].Visit_Address__c.contains('Delhi'), visits[1].Visit_Address__c);
            // No shipping address: billing address is used.
            Assert.isTrue(visits[2].Visit_Address__c.contains('Kolkata'), visits[2].Visit_Address__c);

            Assert.areEqual(4, [SELECT Total_Visits__c FROM Create_Day_Plan__c WHERE Id = :plan.Id].Total_Visits__c);
        }
    }

    @IsTest
    static void keepsGivenSequenceAndNumbersAfterIt() {
        System.runAs(planner()) {
            Create_Day_Plan__c plan = newPlan();
            Day_Plan_Visit__c fixed = new Day_Plan_Visit__c(
                Day_Plan__c = plan.Id,
                Account__c = accountId('Shipping Account'),
                Sequence__c = 5
            );
            Day_Plan_Visit__c auto = new Day_Plan_Visit__c(Day_Plan__c = plan.Id, Lead__c = leadId());
            insert new List<Day_Plan_Visit__c>{ fixed, auto };

            Assert.areEqual(5, [SELECT Sequence__c FROM Day_Plan_Visit__c WHERE Id = :fixed.Id].Sequence__c);
            Assert.areEqual(6, [SELECT Sequence__c FROM Day_Plan_Visit__c WHERE Id = :auto.Id].Sequence__c);
        }
    }

    @IsTest
    static void requiresExactlyOneOfAccountOrLead() {
        System.runAs(planner()) {
            Create_Day_Plan__c plan = newPlan();
            Assert.isFalse(Database.insert(new Day_Plan_Visit__c(Day_Plan__c = plan.Id), false).isSuccess());
            Assert.isFalse(
                Database.insert(
                        new Day_Plan_Visit__c(
                            Day_Plan__c = plan.Id,
                            Account__c = accountId('Shipping Account'),
                            Lead__c = leadId()
                        ),
                        false
                    )
                    .isSuccess()
            );
        }
    }

    @IsTest
    static void countsCompletedVisits() {
        System.runAs(planner()) {
            Create_Day_Plan__c plan = newPlan();
            Day_Plan_Visit__c visit = new Day_Plan_Visit__c(Day_Plan__c = plan.Id, Lead__c = leadId());
            insert visit;
            // Day Plan cannot be changed after creation, so update only the status (as the UI does).
            update new Day_Plan_Visit__c(Id = visit.Id, Status__c = 'Visited');
            Assert.areEqual(1, [SELECT Visits_Completed__c FROM Create_Day_Plan__c WHERE Id = :plan.Id].Visits_Completed__c);
        }
    }
}