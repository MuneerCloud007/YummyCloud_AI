/**
 * Reads the Default record of WhatsApp_Config__mdt.
 * Tests can replace the record through WhatsAppConfig.testOverride.
 */
public without sharing class WhatsAppConfig {

    @TestVisible
    private static WhatsApp_Config__mdt testOverride;
    private static WhatsApp_Config__mdt cached;

    public static WhatsApp_Config__mdt get() {
        if (testOverride != null) {
            return testOverride;
        }
        if (cached == null) {
            cached = WhatsApp_Config__mdt.getInstance('Default');
            if (cached == null) {
                throw new WhatsAppException('WhatsApp_Config__mdt record "Default" is missing.');
            }
        }
        return cached;
    }

    public class WhatsAppException extends Exception {}
}
