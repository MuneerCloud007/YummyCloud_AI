/**
 * When a Lead is converted and the user is checked in at that same Lead,
 * check the user out automatically with the same address as the check-in.
 * The check-out steps live in LeadConversionCheckOut.
 */
trigger LeadConversionTrigger on Lead(after update) {
    Set<Id> convertedLeadIds = new Set<Id>();
    for (Lead newLead : Trigger.new) {
        if (newLead.IsConverted && !Trigger.oldMap.get(newLead.Id).IsConverted) {
            convertedLeadIds.add(newLead.Id);
        }
    }
    LeadConversionCheckOut.checkOutOpenVisits(convertedLeadIds);
}