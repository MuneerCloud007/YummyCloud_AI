/**
 * Day Plan Visit trigger logic.
 *
 * Before insert: a visit saved without a Sequence is put at the end of its
 * day plan (highest existing Sequence + 1), in the order the visits are saved.
 *
 * Account-or-Lead and no-visits-on-past-plans rules are validation rules on the object.
 */
public without sharing class DayPlanVisitTriggerHandler {
    // without sharing + SYSTEM_MODE: the last Sequence must come from every visit in the plan.

    public static void fillSequence(List<Day_Plan_Visit__c> visits) {
        Set<Id> planIds = new Set<Id>();
        for (Day_Plan_Visit__c visit : visits) {
            if (visit.Sequence__c == null) {
                planIds.add(visit.Day_Plan__c);
            }
        }
        if (planIds.isEmpty()) {
            return;
        }

        Map<Id, Integer> lastSequence = new Map<Id, Integer>();
        for (AggregateResult row : [
            SELECT Day_Plan__c planId, MAX(Sequence__c) lastSeq
            FROM Day_Plan_Visit__c
            WHERE Day_Plan__c IN :planIds
            WITH SYSTEM_MODE
            GROUP BY Day_Plan__c
        ]) {
            Decimal lastSeq = (Decimal) row.get('lastSeq');
            lastSequence.put((Id) row.get('planId'), lastSeq == null ? 0 : lastSeq.intValue());
        }
        // Visits given a Sequence in this same save also count, so new ones go after them.
        for (Day_Plan_Visit__c visit : visits) {
            if (visit.Sequence__c != null && planIds.contains(visit.Day_Plan__c)) {
                Integer last = lastSequence.get(visit.Day_Plan__c);
                lastSequence.put(visit.Day_Plan__c, Math.max(last == null ? 0 : last, visit.Sequence__c.intValue()));
            }
        }

        for (Day_Plan_Visit__c visit : visits) {
            if (visit.Sequence__c == null) {
                Integer last = lastSequence.get(visit.Day_Plan__c);
                Integer next = (last == null ? 0 : last) + 1;
                visit.Sequence__c = next;
                lastSequence.put(visit.Day_Plan__c, next);
            }
        }
    }
}