/**
 * Marks the Day Plan visit Completed when its Account / Lead is checked in and
 * checked out by the plan's user on the plan date.
 */
trigger DayPlanCheckInTrigger on Check_In__c(after insert, after update) {
    DayPlanCheckInTriggerHandler.completeVisits(Trigger.new, Trigger.oldMap);
}