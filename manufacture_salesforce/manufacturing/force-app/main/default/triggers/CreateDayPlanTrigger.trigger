/**
 * Day plan defaults and the one-plan-per-user-per-day rule (see CreateDayPlanTriggerHandler).
 * After a plan's date or user changes, its visit statuses are checked again
 * against that user's check-ins (see DayPlanCheckInTriggerHandler).
 */
trigger CreateDayPlanTrigger on Create_Day_Plan__c(before insert, before update, after update) {
    if (Trigger.isBefore) {
        CreateDayPlanTriggerHandler.beforeSave(Trigger.new, Trigger.oldMap);
    } else {
        DayPlanCheckInTriggerHandler.recheckVisitsOfChangedPlans(Trigger.new, Trigger.oldMap);
    }
}