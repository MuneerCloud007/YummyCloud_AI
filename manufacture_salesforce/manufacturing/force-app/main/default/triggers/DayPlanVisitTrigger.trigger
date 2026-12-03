/**
 * Numbers new day plan visits in order (see DayPlanVisitTriggerHandler) and saves a
 * visit as Completed when its place was already checked in and out that day
 * (see DayPlanCheckInTriggerHandler).
 */
trigger DayPlanVisitTrigger on Day_Plan_Visit__c(before insert) {
    DayPlanVisitTriggerHandler.fillSequence(Trigger.new);
    DayPlanCheckInTriggerHandler.completeFromEarlierCheckIns(Trigger.new);
}