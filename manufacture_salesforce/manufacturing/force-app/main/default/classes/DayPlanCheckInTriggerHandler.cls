/**
 * Check-in → Day Plan link. When a check-in is completed (checked in and checked
 * out), the matching Day Plan visit becomes Completed (API value Visited): same
 * user (Salesperson = plan's Assigned To), same date (Check In Date = Plan Date)
 * and same Account / Lead. Check-ins at places that are not in a plan change nothing.
 *
 * Runs without sharing: the salesperson may not own the plan, but the plan is theirs
 * to work. A failed visit update never blocks the check-out.
 */
public without sharing class DayPlanCheckInTriggerHandler {
    public static final String CHECK_IN_COMPLETED = 'Completed';
    public static final String VISIT_COMPLETED = 'Visited';
    public static final String VISIT_PLANNED = 'Planned';

    public static void completeVisits(List<Check_In__c> checkIns, Map<Id, Check_In__c> oldMap) {
        List<Check_In__c> done = new List<Check_In__c>();
        for (Check_In__c checkIn : checkIns) {
            Check_In__c old = oldMap == null ? null : oldMap.get(checkIn.Id);
            Boolean justCompleted = isCompleted(checkIn) && (old == null || !isCompleted(old));
            if (justCompleted) {
                done.add(checkIn);
            }
        }
        markVisitsCompleted(done);
    }

    /**
     * One-time fill after deploy: completes plan visits for check-ins finished in
     * the last 30 days. Returns how many visits were updated.
     */
    public static Integer completeFromRecentCheckIns() {
        return markVisitsCompleted(
            [
                SELECT Id, Salesperson__c, Check_In_Date__c, Account__c, Lead__c, Status__c, Check_In_Time__c, Check_Out_Time__c
                FROM Check_In__c
                WHERE Status__c = :CHECK_IN_COMPLETED AND Check_In_Date__c = LAST_N_DAYS:30
                WITH SYSTEM_MODE
            ]
        );
    }

    /**
     * Before insert of Day Plan visits: a place the plan's user already checked in and
     * checked out at on the plan date (before the plan or visit was made) is saved as
     * Completed straight away. Check-ins of other days never count.
     */
    public static void completeFromEarlierCheckIns(List<Day_Plan_Visit__c> visits) {
        Set<Id> planIds = new Set<Id>();
        Set<Id> records = new Set<Id>();
        for (Day_Plan_Visit__c visit : visits) {
            Id recordId = visit.Account__c != null ? visit.Account__c : visit.Lead__c;
            if (visit.Status__c != VISIT_COMPLETED && visit.Day_Plan__c != null && recordId != null) {
                planIds.add(visit.Day_Plan__c);
                records.add(recordId);
            }
        }
        if (planIds.isEmpty()) {
            return;
        }
        Map<Id, Create_Day_Plan__c> plans = new Map<Id, Create_Day_Plan__c>(
            [
                SELECT Id, Assigned_To__c, Plan_Date__c
                FROM Create_Day_Plan__c
                WHERE Id IN :planIds AND Assigned_To__c != NULL AND Plan_Date__c != NULL
                WITH SYSTEM_MODE
            ]
        );
        Set<Id> users = new Set<Id>();
        Set<Date> dates = new Set<Date>();
        for (Create_Day_Plan__c plan : plans.values()) {
            users.add(plan.Assigned_To__c);
            dates.add(plan.Plan_Date__c);
        }
        Set<String> keys = completedCheckInKeys(users, dates, records);
        if (keys.isEmpty()) {
            return;
        }
        for (Day_Plan_Visit__c visit : visits) {
            Create_Day_Plan__c plan = plans.get(visit.Day_Plan__c);
            Id recordId = visit.Account__c != null ? visit.Account__c : visit.Lead__c;
            if (plan != null && recordId != null && keys.contains(key(plan.Assigned_To__c, plan.Plan_Date__c, recordId))) {
                visit.Status__c = VISIT_COMPLETED;
            }
        }
    }

    /**
     * After update of Day Plans: when a plan's Plan Date or Assigned To changes, its
     * Pending / Completed visits are checked again against the new user and date -
     * Completed when that user checked in and out there that day, else Pending.
     * Skipped visits are left as they are.
     */
    public static void recheckVisitsOfChangedPlans(List<Create_Day_Plan__c> plans, Map<Id, Create_Day_Plan__c> oldMap) {
        Map<Id, Create_Day_Plan__c> changed = new Map<Id, Create_Day_Plan__c>();
        for (Create_Day_Plan__c plan : plans) {
            Create_Day_Plan__c old = oldMap.get(plan.Id);
            if (plan.Plan_Date__c != old.Plan_Date__c || plan.Assigned_To__c != old.Assigned_To__c) {
                changed.put(plan.Id, plan);
            }
        }
        if (changed.isEmpty()) {
            return;
        }
        List<Day_Plan_Visit__c> visits = [
            SELECT Id, Day_Plan__c, Account__c, Lead__c, Status__c
            FROM Day_Plan_Visit__c
            WHERE Day_Plan__c IN :changed.keySet() AND Status__c IN (:VISIT_PLANNED, :VISIT_COMPLETED)
            WITH SYSTEM_MODE
        ];
        Set<Id> users = new Set<Id>();
        Set<Date> dates = new Set<Date>();
        Set<Id> records = new Set<Id>();
        for (Create_Day_Plan__c plan : changed.values()) {
            if (plan.Assigned_To__c != null && plan.Plan_Date__c != null) {
                users.add(plan.Assigned_To__c);
                dates.add(plan.Plan_Date__c);
            }
        }
        for (Day_Plan_Visit__c visit : visits) {
            records.add(visit.Account__c != null ? visit.Account__c : visit.Lead__c);
        }
        Set<String> keys = users.isEmpty() ? new Set<String>() : completedCheckInKeys(users, dates, records);

        List<Day_Plan_Visit__c> updates = new List<Day_Plan_Visit__c>();
        for (Day_Plan_Visit__c visit : visits) {
            Create_Day_Plan__c plan = changed.get(visit.Day_Plan__c);
            Id recordId = visit.Account__c != null ? visit.Account__c : visit.Lead__c;
            Boolean done =
                plan.Assigned_To__c != null &&
                plan.Plan_Date__c != null &&
                keys.contains(key(plan.Assigned_To__c, plan.Plan_Date__c, recordId));
            String status = done ? VISIT_COMPLETED : VISIT_PLANNED;
            if (visit.Status__c != status) {
                updates.add(new Day_Plan_Visit__c(Id = visit.Id, Status__c = status));
            }
        }
        if (!updates.isEmpty()) {
            Database.update(updates, AccessLevel.SYSTEM_MODE);
        }
    }

    /** user|date|record keys of the completed (checked in and out) check-ins for those users, dates and places. */
    private static Set<String> completedCheckInKeys(Set<Id> users, Set<Date> dates, Set<Id> records) {
        Set<String> keys = new Set<String>();
        if (users.isEmpty() || records.isEmpty()) {
            return keys;
        }
        for (Check_In__c checkIn : [
            SELECT Salesperson__c, Check_In_Date__c, Account__c, Lead__c
            FROM Check_In__c
            WHERE
                Status__c = :CHECK_IN_COMPLETED
                AND Check_In_Time__c != NULL
                AND Check_Out_Time__c != NULL
                AND Salesperson__c IN :users
                AND Check_In_Date__c IN :dates
                AND (Account__c IN :records
                OR Lead__c IN :records)
            WITH SYSTEM_MODE
        ]) {
            Id recordId = checkIn.Account__c != null ? checkIn.Account__c : checkIn.Lead__c;
            keys.add(key(checkIn.Salesperson__c, checkIn.Check_In_Date__c, recordId));
        }
        return keys;
    }

    private static Boolean isCompleted(Check_In__c checkIn) {
        return checkIn.Status__c == CHECK_IN_COMPLETED && checkIn.Check_In_Time__c != null && checkIn.Check_Out_Time__c != null;
    }

    private static Integer markVisitsCompleted(List<Check_In__c> checkIns) {
        Set<String> keys = new Set<String>();
        Set<Id> users = new Set<Id>();
        Set<Date> dates = new Set<Date>();
        Set<Id> records = new Set<Id>();
        for (Check_In__c checkIn : checkIns) {
            Id recordId = checkIn.Account__c != null ? checkIn.Account__c : checkIn.Lead__c;
            if (!isCompleted(checkIn) || recordId == null || checkIn.Salesperson__c == null || checkIn.Check_In_Date__c == null) {
                continue;
            }
            keys.add(key(checkIn.Salesperson__c, checkIn.Check_In_Date__c, recordId));
            users.add(checkIn.Salesperson__c);
            dates.add(checkIn.Check_In_Date__c);
            records.add(recordId);
        }
        if (keys.isEmpty()) {
            return 0;
        }
        List<Day_Plan_Visit__c> updates = new List<Day_Plan_Visit__c>();
        for (Day_Plan_Visit__c visit : [
            SELECT Id, Account__c, Lead__c, Day_Plan__r.Assigned_To__c, Day_Plan__r.Plan_Date__c
            FROM Day_Plan_Visit__c
            WHERE
                Status__c != :VISIT_COMPLETED
                AND Day_Plan__r.Assigned_To__c IN :users
                AND Day_Plan__r.Plan_Date__c IN :dates
                AND (Account__c IN :records
                OR Lead__c IN :records)
            WITH SYSTEM_MODE
        ]) {
            Id recordId = visit.Account__c != null ? visit.Account__c : visit.Lead__c;
            if (keys.contains(key(visit.Day_Plan__r.Assigned_To__c, visit.Day_Plan__r.Plan_Date__c, recordId))) {
                updates.add(new Day_Plan_Visit__c(Id = visit.Id, Status__c = VISIT_COMPLETED));
            }
        }
        Integer updated = 0;
        for (Database.SaveResult result : Database.update(updates, false, AccessLevel.SYSTEM_MODE)) {
            if (result.isSuccess()) {
                updated++;
            } else {
                System.debug(LoggingLevel.WARN, 'Day plan visit not completed: ' + result.getErrors());
            }
        }
        return updated;
    }

    private static String key(Id userId, Date day, Id recordId) {
        return String.valueOf(userId).left(15) + '|' + String.valueOf(day) + '|' + String.valueOf(recordId).left(15);
    }
}