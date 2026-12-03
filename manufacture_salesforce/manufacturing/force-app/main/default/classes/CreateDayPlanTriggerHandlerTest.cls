@IsTest
private class CreateDayPlanTriggerHandlerTest {
    @TestSetup
    static void setup() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        Id permissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Day_Plan_User' LIMIT 1].Id;
        List<User> users = new List<User>{ newUser(p.Id, 'dpplanner'), newUser(p.Id, 'dpother') };
        insert users;
        List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
        for (User u : users) {
            assignments.add(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = permissionSetId));
        }
        insert assignments;
    }

    private static User newUser(Id profileId, String prefix) {
        String unique = prefix + String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        return new User(
            Alias = prefix.left(8),
            Email = unique + '@example.com',
            Username = unique + '@example.com.test',
            LastName = prefix,
            ProfileId = profileId,
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = UserInfo.getTimeZone().getID()
        );
    }

    private static User user(String prefix) {
        return [SELECT Id FROM User WHERE LastName = :prefix LIMIT 1];
    }

    private static Create_Day_Plan__c plan(Id userId, Date planDate) {
        return new Create_Day_Plan__c(Assigned_To__c = userId, Plan_Date__c = planDate);
    }

    @IsTest
    static void defaultsAssigneeStatusAndKey() {
        User planner = user('dpplanner');
        Create_Day_Plan__c p = new Create_Day_Plan__c(Plan_Date__c = Date.today());
        System.runAs(planner) {
            insert p;
        }

        p = [SELECT Assigned_To__c, Status__c, User_Day_Key__c FROM Create_Day_Plan__c WHERE Id = :p.Id WITH SYSTEM_MODE];
        Assert.areEqual(planner.Id, p.Assigned_To__c);
        Assert.areEqual('Pending', p.Status__c);
        Assert.areEqual(CreateDayPlanTriggerHandler.userDayKey(planner.Id, Date.today()), p.User_Day_Key__c);
    }

    @IsTest
    static void canPlanForAnotherUserAndFutureDays() {
        User planner = user('dpplanner');
        User other = user('dpother');
        System.runAs(planner) {
            insert new List<Create_Day_Plan__c>{
                plan(other.Id, Date.today()),
                plan(other.Id, Date.today().addDays(1)),
                plan(planner.Id, Date.today())
            };
        }
        Assert.areEqual(3, [SELECT COUNT() FROM Create_Day_Plan__c]);

        // The assigned user can see and update a plan someone else created for them.
        System.runAs(other) {
            Create_Day_Plan__c mine = [
                SELECT Id
                FROM Create_Day_Plan__c
                WHERE Assigned_To__c = :other.Id AND Plan_Date__c = :Date.today()
            ];
            mine.Status__c = 'Completed';
            update mine;
        }
    }

    @IsTest
    static void blocksSecondPlanSameUserSameDay() {
        User planner = user('dpplanner');
        User other = user('dpother');
        System.runAs(planner) {
            insert plan(other.Id, Date.today().addDays(2));
        }
        // A different user creating a second plan for the same person and day is still blocked.
        System.runAs(other) {
            try {
                insert plan(other.Id, Date.today().addDays(2));
                Assert.fail('Expected duplicate day plan to be rejected');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('Only one plan per user per day'), e.getMessage());
            }
        }
    }

    @IsTest
    static void blocksDuplicatesWithinOneSave() {
        User planner = user('dpplanner');
        List<Database.SaveResult> results;
        System.runAs(planner) {
            results = Database.insert(
                new List<Create_Day_Plan__c>{ plan(planner.Id, Date.today()), plan(planner.Id, Date.today()) },
                false
            );
        }
        Assert.isTrue(results[0].isSuccess());
        Assert.isFalse(results[1].isSuccess());
    }

    @IsTest
    static void blocksMovingPlanOntoTakenDay() {
        User planner = user('dpplanner');
        System.runAs(planner) {
            Create_Day_Plan__c first = plan(planner.Id, Date.today());
            Create_Day_Plan__c second = plan(planner.Id, Date.today().addDays(1));
            insert new List<Create_Day_Plan__c>{ first, second };

            second.Plan_Date__c = Date.today();
            Assert.isFalse(Database.update(second, false).isSuccess());

            // Saving a plan without changing its day is fine.
            first.Status__c = 'Completed';
            update first;
        }
    }

    @IsTest
    static void blocksPastDate() {
        User planner = user('dpplanner');
        Database.SaveResult result;
        System.runAs(planner) {
            result = Database.insert(plan(planner.Id, Date.today().addDays(-1)), false);
        }
        Assert.isFalse(result.isSuccess());
        Assert.isTrue(result.getErrors()[0].getMessage().contains('past date'), result.getErrors()[0].getMessage());
    }
}