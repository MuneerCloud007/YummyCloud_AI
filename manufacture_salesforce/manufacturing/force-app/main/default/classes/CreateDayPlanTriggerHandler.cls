/**
 * Day Plan (Create_Day_Plan__c) trigger logic.
 *
 * Before save: Assigned To defaults to the current user and Status to Pending.
 * Each plan gets User Day Key = Assigned To Id + Plan Date, and a plan whose
 * user already has a plan that day (in the database or earlier in the same
 * save) is rejected with a readable error. User Day Key is a unique field, so
 * the database still blocks duplicates if two saves race each other.
 *
 * The no-past-dates rule is a validation rule on the object. The Account and
 * Lead stops of the plan are Day_Plan_Visit__c child records.
 */
public without sharing class CreateDayPlanTriggerHandler {
    // without sharing + SYSTEM_MODE: the duplicate check must see every user's plans and the
    // hidden User Day Key, whatever the org-wide default or the user's field access is.

    public static void beforeSave(List<Create_Day_Plan__c> plans, Map<Id, Create_Day_Plan__c> oldMap) {
        Map<String, Create_Day_Plan__c> planByKey = new Map<String, Create_Day_Plan__c>();
        // Rejected plans, and the name of the plan each clashes with (blank when the clash is within this save).
        // Kept as two lists: SObject map keys compare by field values, so identical plans would collapse.
        List<Create_Day_Plan__c> rejected = new List<Create_Day_Plan__c>();
        List<String> clashNames = new List<String>();
        for (Create_Day_Plan__c plan : plans) {
            if (plan.Assigned_To__c == null) {
                plan.Assigned_To__c = UserInfo.getUserId();
            }
            if (String.isBlank(plan.Status__c)) {
                plan.Status__c = 'Pending';
            }
            if (plan.Plan_Date__c == null) {
                plan.User_Day_Key__c = null;
                continue;
            }
            String key = userDayKey(plan.Assigned_To__c, plan.Plan_Date__c);
            plan.User_Day_Key__c = key;
            if (planByKey.containsKey(key)) {
                rejected.add(plan);
                clashNames.add('');
            } else {
                planByKey.put(key, plan);
            }
        }
        if (planByKey.isEmpty()) {
            return;
        }

        Set<Id> savingIds = oldMap == null ? new Set<Id>() : oldMap.keySet();
        for (Create_Day_Plan__c existing : [
            SELECT Id, Name, User_Day_Key__c
            FROM Create_Day_Plan__c
            WHERE User_Day_Key__c IN :planByKey.keySet() AND Id NOT IN :savingIds
            WITH SYSTEM_MODE
        ]) {
            rejected.add(planByKey.get(existing.User_Day_Key__c));
            clashNames.add(existing.Name);
        }
        addErrors(rejected, clashNames);
    }

    @TestVisible
    private static String userDayKey(Id userId, Date planDate) {
        return String.valueOf(userId).left(15) + '_' + String.valueOf(planDate);
    }

    private static void addErrors(List<Create_Day_Plan__c> rejected, List<String> clashNames) {
        if (rejected.isEmpty()) {
            return;
        }
        Set<Id> userIds = new Set<Id>();
        for (Create_Day_Plan__c plan : rejected) {
            userIds.add(plan.Assigned_To__c);
        }
        Map<Id, User> users = new Map<Id, User>([SELECT Name FROM User WHERE Id IN :userIds WITH SYSTEM_MODE]);
        for (Integer i = 0; i < rejected.size(); i++) {
            Create_Day_Plan__c plan = rejected[i];
            User assignee = users.get(plan.Assigned_To__c);
            String existingName = clashNames[i];
            plan.Plan_Date__c.addError(
                (assignee == null ? 'This user' : assignee.Name) +
                    ' already has a day plan on ' +
                    plan.Plan_Date__c.format() +
                    (String.isBlank(existingName) ? '' : ' (' + existingName + ')') +
                    '. Only one plan per user per day is allowed.'
            );
        }
    }
}