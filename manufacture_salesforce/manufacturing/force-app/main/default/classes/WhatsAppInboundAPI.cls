/**
 * Endpoint the Node.js server calls with an OAuth access token (client credentials flow,
 * External Client App "WhatsApp Node"). Runs as the app's run-as user.
 * URL: https://manufacturing-prod-dev-ed.develop.my.salesforce.com/services/apexrest/whatsapp/inbound
 * Header: Authorization: Bearer <access_token>
 *
 * Body: { "event": "lead_update" | "handover" | "new_message", "phone": "+91...", ... }
 * See WhatsAppLeadService for each event's fields.
 *
 * Optional HMAC (WhatsApp_Config__mdt.HMAC_Enabled__c):
 *   X-Timestamp: unix seconds
 *   X-Signature: hex( HMAC-SHA256( secret, timestamp + '.' + rawBody ) )
 */
@RestResource(urlMapping='/whatsapp/inbound')
global without sharing class WhatsAppInboundAPI {

    @TestVisible
    private static final Integer MAX_CLOCK_SKEW_SECONDS = 300;

    @HttpPost
    global static void doPost() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        res.addHeader('Content-Type', 'application/json');

        Map<String, Object> out;
        Integer status = 200;
        try {
            String body = req.requestBody == null ? '' : req.requestBody.toString();
            verifySignature(req, body);

            Map<String, Object> payload;
            try {
                payload = (Map<String, Object>) JSON.deserializeUntyped(body);
            } catch (Exception e) {
                throw WhatsAppLeadService.fail(400, 'Body must be a JSON object.');
            }
            out = WhatsAppLeadService.handle(payload);
            out.put('success', true);
        } catch (WhatsAppLeadService.InboundException e) {
            status = e.statusCode;
            out = errorBody(e.getMessage());
        } catch (DmlException e) {
            status = 400;
            out = errorBody(e.getDmlMessage(0));
        } catch (Exception e) {
            status = 500;
            out = errorBody(e.getTypeName() + ': ' + e.getMessage());
        }
        res.statusCode = status;
        res.responseBody = Blob.valueOf(JSON.serialize(out));
    }

    private static Map<String, Object> errorBody(String message) {
        return new Map<String, Object>{ 'success' => false, 'error' => message };
    }

    @TestVisible
    private static void verifySignature(RestRequest req, String body) {
        WhatsApp_Config__mdt cfg = WhatsAppConfig.get();
        if (!cfg.HMAC_Enabled__c) {
            return;
        }
        String ts = req.headers.get('X-Timestamp');
        String sig = req.headers.get('X-Signature');
        if (String.isBlank(ts) || String.isBlank(sig)) {
            throw WhatsAppLeadService.fail(401, 'Missing X-Timestamp or X-Signature header.');
        }
        Long sent;
        try {
            sent = Long.valueOf(ts);
        } catch (Exception e) {
            throw WhatsAppLeadService.fail(401, 'Invalid X-Timestamp.');
        }
        Long now = Datetime.now().getTime() / 1000;
        if (Math.abs(now - sent) > MAX_CLOCK_SKEW_SECONDS) {
            throw WhatsAppLeadService.fail(401, 'Request timestamp is too old.');
        }
        if (!sig.equalsIgnoreCase(sign(ts, body, cfg.Shared_Secret__c))) {
            throw WhatsAppLeadService.fail(401, 'Invalid signature.');
        }
    }

    @TestVisible
    private static String sign(String ts, String body, String secret) {
        Blob mac = Crypto.generateMac('hmacSHA256', Blob.valueOf(ts + '.' + body), Blob.valueOf(secret == null ? '' : secret));
        return EncodingUtil.convertToHex(mac);
    }
}
