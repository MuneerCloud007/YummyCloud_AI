/**
 * Keeps Lead.WhatsApp_Number__c in E.164 (+919876543210), whoever saves the Lead,
 * so the WhatsApp integration always finds it (it matches the exact number).
 */
trigger LeadWhatsAppNumberTrigger on Lead (before insert, before update) {
    for (Lead l : Trigger.new) {
        if (String.isNotBlank(l.WhatsApp_Number__c)) {
            String normalized = WhatsAppLeadService.normalizePhone(l.WhatsApp_Number__c);
            if (normalized != null) {
                l.WhatsApp_Number__c = normalized;
            }
        }
    }
}
