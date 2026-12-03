/**
 * Backend for the whatsappChat LWC on the Lead page.
 * Calls the Node.js server through the Named Credential in WhatsApp_Config__mdt
 * (Node_WhatsApp_API). Routes: see ai/.claude/salesforce-integration.md, part 2.
 */
public with sharing class WhatsAppChatController {

    private static final Integer TIMEOUT_MS = 20000;
    private static final String BASE_PATH = '/api/v1/salesforce';
    private static final List<String> QUESTION_FIELDS = new List<String>{
        'Question_1__c', 'Question_2__c', 'Question_3__c', 'Question_4__c', 'Question_5__c'
    };

    // ------------------------------------------------------------------ API for the LWC

    /** Messages (newest page, or older than `before`) plus the chat state. */
    @AuraEnabled
    public static Map<String, Object> getChat(Id leadId, String before) {
        Lead l = loadLead(leadId);
        String query = '?phone=' + EncodingUtil.urlEncode(l.WhatsApp_Number__c, 'UTF-8') + '&limit=50';
        if (String.isNotBlank(before)) {
            query += '&before=' + EncodingUtil.urlEncode(before, 'UTF-8');
        }
        Map<String, Object> res = call('GET', '/messages' + query, null);
        syncChatMode(l, (String) res.get('mode'));
        res.put('chatMode', l.Chat_Mode__c);
        return res;
    }

    /** Agent reply. Node accepts it only in human (Agent) mode and within 24 hours. */
    @AuraEnabled
    public static Map<String, Object> sendMessage(Id leadId, String text) {
        if (String.isBlank(text)) {
            throw error('Type a message first.');
        }
        Lead l = loadLead(leadId);
        Map<String, Object> body = agentInfo();
        body.put('phone', l.WhatsApp_Number__c);
        body.put('text', text.trim());
        return call('POST', '/send', body);
    }

    /** mode = 'Agent' (take over) or 'Bot' (hand back). */
    @AuraEnabled
    public static Map<String, Object> setMode(Id leadId, String mode, String note) {
        if (mode != 'Agent' && mode != 'Bot') {
            throw error('Unknown mode: ' + mode);
        }
        Lead l = loadLead(leadId);
        if (mode == 'Agent') {
            Integer answered = answeredCount(l);
            if (answered < QUESTION_FIELDS.size()) {
                throw error('Take over is available only when all 5 qualification questions are answered (' + answered + '/5).');
            }
        }
        Map<String, Object> body = agentInfo();
        body.put('phone', l.WhatsApp_Number__c);
        body.put('mode', mode == 'Agent' ? 'human' : 'ai');
        if (mode == 'Agent') {
            body.put('reason', String.isBlank(note) ? 'Taken over from Salesforce' : note);
        } else {
            body.put('note', String.isBlank(note) ? '' : note);
        }
        Map<String, Object> res = call('POST', '/mode', body);
        syncChatMode(l, mode == 'Agent' ? 'human' : 'ai');
        res.put('chatMode', mode);
        return res;
    }

    @AuraEnabled
    public static Map<String, Object> markRead(Id leadId) {
        Lead l = loadLead(leadId);
        return call('POST', '/read', new Map<String, Object>{ 'phone' => l.WhatsApp_Number__c });
    }

    // ------------------------------------------------------------------ helpers

    private static Lead loadLead(Id leadId) {
        List<Lead> leads = [
            SELECT Id, WhatsApp_Number__c, MobilePhone, Chat_Mode__c,
                   Question_1__c, Question_2__c, Question_3__c, Question_4__c, Question_5__c
            FROM Lead WHERE Id = :leadId LIMIT 1
        ];
        if (leads.isEmpty()) {
            throw error('Lead not found.');
        }
        Lead l = leads[0];
        if (String.isBlank(l.WhatsApp_Number__c)) {
            String phone = WhatsAppLeadService.normalizePhone(l.MobilePhone);
            if (String.isBlank(phone)) {
                throw error('This Lead has no WhatsApp number.');
            }
            l.WhatsApp_Number__c = phone;
        }
        return l;
    }

    private static Integer answeredCount(Lead l) {
        Integer n = 0;
        for (String f : QUESTION_FIELDS) {
            if (String.isNotBlank((String) l.get(f))) {
                n++;
            }
        }
        return n;
    }

    /** Keeps Lead.Chat_Mode__c in step with Node (ai -> Bot, human -> Agent). */
    private static void syncChatMode(Lead l, String nodeMode) {
        String mode = nodeMode == 'human' ? 'Agent' : (nodeMode == 'ai' ? 'Bot' : null);
        if (mode == null || mode == l.Chat_Mode__c) {
            return;
        }
        l.Chat_Mode__c = mode;
        if (Schema.SObjectType.Lead.fields.Chat_Mode__c.isUpdateable()) {
            update new Lead(Id = l.Id, Chat_Mode__c = mode);
        }
    }

    private static Map<String, Object> agentInfo() {
        return new Map<String, Object>{
            'agentName' => UserInfo.getName(),
            'agentEmail' => UserInfo.getUserEmail(),
            'salesforceUserId' => UserInfo.getUserId()
        };
    }

    @TestVisible
    private static Map<String, Object> call(String method, String path, Map<String, Object> body) {
        String credential = WhatsAppConfig.get().Node_Named_Credential__c;
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + (String.isBlank(credential) ? 'Node_WhatsApp_API' : credential) + BASE_PATH + path);
        req.setMethod(method);
        req.setTimeout(TIMEOUT_MS);
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('Accept', 'application/json');
        req.setHeader('ngrok-skip-browser-warning', 'true');
        if (body != null) {
            req.setBody(JSON.serialize(body));
        }

        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (Exception e) {
            throw error('Could not reach the WhatsApp server: ' + e.getMessage());
        }

        Map<String, Object> out;
        try {
            out = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        } catch (Exception e) {
            out = null;
        }
        Integer status = res.getStatusCode();
        if (status >= 200 && status < 300 && out != null) {
            return out;
        }
        String message = out != null && out.get('error') != null
            ? String.valueOf(out.get('error'))
            : 'WhatsApp server returned HTTP ' + status + '.';
        String code = out != null && out.get('code') != null ? String.valueOf(out.get('code')) : null;
        throw error(friendly(code, status, message));
    }

    private static String friendly(String code, Integer status, String message) {
        if (code == 'not_human_mode') {
            return 'Click "Take over" before replying. The bot is handling this chat.';
        }
        if (code == 'outside_24h_window') {
            return 'The customer last wrote more than 24 hours ago. WhatsApp allows only template messages now.';
        }
        if (code == 'held_by_other_agent') {
            return 'Another agent is already handling this chat. ' + message;
        }
        if (status == 401) {
            return 'The WhatsApp server rejected the API key. Check the Node WhatsApp API credential.';
        }
        if (status == 502 || status == 503 || status == 504) {
            return 'The WhatsApp server is not reachable (HTTP ' + status + '). Is the Node app and ngrok running? ' + message;
        }
        return message;
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}
