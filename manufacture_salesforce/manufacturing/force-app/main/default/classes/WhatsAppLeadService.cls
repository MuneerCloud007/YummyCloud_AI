/**
 * Business logic for events sent by the Node.js WhatsApp server.
 *
 * lead_update : { phone, name | firstName/lastName, email, company, product,
 *                 answers: { q1..q5 } }
 *   - New Lead: owner from config (Atul Gupta), record type YummyCloud AI, source WhatsApp.
 *   - Existing Lead: only EMPTY fields are filled; nothing is overwritten.
 *   - All 5 answers filled -> one follow-up Task to a random active user of the config profile.
 * handover    : { phone } -> Chat_Mode__c = Agent, notify the Lead owner.
 * new_message : { phone, timestamp? } -> Last_WhatsApp_Message_At__c.
 */
public without sharing class WhatsAppLeadService {

    public static final Set<String> EVENTS = new Set<String>{ 'lead_update', 'handover', 'new_message' };
    public static final String NOTIFICATION_TYPE = 'WhatsApp_Alert';
    private static final List<String> QUESTION_FIELDS = new List<String>{
        'Question_1__c', 'Question_2__c', 'Question_3__c', 'Question_4__c', 'Question_5__c'
    };

    public class InboundException extends Exception {
        public Integer statusCode = 400;
    }

    /** Builds an InboundException carrying the HTTP status to return. */
    public static InboundException fail(Integer statusCode, String message) {
        InboundException e = new InboundException(message);
        e.statusCode = statusCode;
        return e;
    }

    public static Map<String, Object> handle(Map<String, Object> p) {
        String event = str(p, 'event');
        String phone = normalizePhone(str(p, 'phone'));
        if (String.isBlank(event)) {
            throw fail(400, '"event" is required.');
        }
        if (String.isBlank(phone)) {
            throw fail(400, '"phone" is required.');
        }
        switch on event {
            when 'lead_update' { return leadUpdate(phone, p); }
            when 'handover'    { return handover(phone); }
            when 'new_message' { return newMessage(phone, p); }
            when else {
                throw fail(400, 'Unknown event "' + event + '".');
            }
        }
    }

    // ---------------------------------------------------------------- lead_update

    private static Map<String, Object> leadUpdate(String phone, Map<String, Object> p) {
        WhatsApp_Config__mdt cfg = WhatsAppConfig.get();
        Map<String, String> incoming = incomingValues(p);
        Lead lead = findLead(phone);
        Boolean created = lead == null;
        List<String> filled = new List<String>();

        if (created) {
            lead = new Lead(WhatsApp_Number__c = phone, MobilePhone = phone, Chat_Mode__c = 'Bot');
            lead.LeadSource = cfg.Lead_Source__c;
            Id ownerId = defaultOwnerId(cfg);
            if (ownerId != null) {
                lead.OwnerId = ownerId;
            }
            Id rtId = recordTypeId(cfg.Lead_Record_Type__c);
            if (rtId != null) {
                lead.RecordTypeId = rtId;
            }
        } else if (String.isBlank(lead.WhatsApp_Number__c)) {
            lead.WhatsApp_Number__c = phone;
            filled.add('WhatsApp_Number__c');
        }

        for (String field : incoming.keySet()) {
            String value = incoming.get(field);
            if (String.isBlank(value)) {
                continue;
            }
            Object current = lead.get(field);
            Boolean isEmpty = current == null || String.isBlank(String.valueOf(current))
                || (field == 'LastName' && isPlaceholderName(lead))
                || (field == 'Company' && current == phone);
            if (created || isEmpty) {
                lead.put(field, value.abbreviate(fieldLength(field)));
                if (!created) {
                    filled.add(field);
                }
            }
        }
        // Company was the phone number until the name was known: use the name now
        if (!created && lead.Company == phone && String.isBlank(incoming.get('Company'))
                && String.isNotBlank(lead.LastName) && lead.LastName != phone) {
            lead.Company = ((String.isBlank(lead.FirstName) ? '' : lead.FirstName + ' ') + lead.LastName).abbreviate(255);
            filled.add('Company');
        }
        // Required fields on a new Lead
        if (String.isBlank(lead.LastName)) {
            lead.LastName = phone;
        }
        if (String.isBlank(lead.Company)) {
            lead.Company = String.isBlank(lead.FirstName) && lead.LastName == phone
                ? phone : (String.isBlank(lead.FirstName) ? '' : lead.FirstName + ' ') + lead.LastName;
        }

        if (created) {
            insert lead;
        } else if (!filled.isEmpty()) {
            update lead;
        }

        Id taskId = createTaskIfComplete(lead, cfg);
        return new Map<String, Object>{
            'leadId' => lead.Id,
            'created' => created,
            'updatedFields' => filled,
            'taskId' => taskId,
            'chatMode' => lead.Chat_Mode__c
        };
    }

    /** Maps the JSON keys to Lead fields. */
    private static Map<String, String> incomingValues(Map<String, Object> p) {
        Map<String, String> v = new Map<String, String>();
        String first = str(p, 'firstName');
        String last = str(p, 'lastName');
        String full = str(p, 'name');
        if (String.isBlank(first) && String.isBlank(last) && String.isNotBlank(full)) {
            full = full.trim();
            Integer sp = full.lastIndexOf(' ');
            if (sp > 0) {
                first = full.substring(0, sp).trim();
                last = full.substring(sp + 1).trim();
            } else {
                last = full;
            }
        }
        v.put('FirstName', first);
        v.put('LastName', last);
        v.put('Email', str(p, 'email'));
        v.put('Company', str(p, 'company'));
        v.put('Product_Interested__c', str(p, 'product'));
        v.put('AI_Lead_Summary__c', str(p, 'summary'));

        Map<String, Object> answers = p.get('answers') instanceof Map<String, Object>
            ? (Map<String, Object>) p.get('answers') : new Map<String, Object>();
        for (Integer i = 1; i <= 5; i++) {
            String a = str(answers, 'q' + i);
            if (String.isBlank(a)) {
                a = str(p, 'q' + i);
            }
            v.put('Question_' + i + '__c', a);
        }
        return v;
    }

    /** Lead was created with only the phone number as its name. */
    private static Boolean isPlaceholderName(Lead l) {
        return String.isBlank(l.LastName) || l.LastName == l.WhatsApp_Number__c || l.LastName == l.MobilePhone;
    }

    private static Integer fieldLength(String field) {
        Integer len = Schema.SObjectType.Lead.fields.getMap().get(field).getDescribe().getLength();
        return len > 0 ? len : 255;
    }

    // ---------------------------------------------------------------- Task

    private static Id createTaskIfComplete(Lead lead, WhatsApp_Config__mdt cfg) {
        if (lead.WhatsApp_Task_Created__c == true) {
            return null;
        }
        for (String f : QUESTION_FIELDS) {
            if (String.isBlank((String) lead.get(f))) {
                return null;
            }
        }
        Id assignee = randomUser(cfg.Task_Assignee_Profile__c);
        if (assignee == null) {
            assignee = lead.OwnerId;
        }
        String name = ((String.isBlank(lead.FirstName) ? '' : lead.FirstName + ' ') + lead.LastName).trim();
        Integer dueIn = cfg.Task_Due_In_Days__c == null ? 0 : cfg.Task_Due_In_Days__c.intValue();

        String description = 'WhatsApp: ' + lead.WhatsApp_Number__c
            + '\nProduct: ' + (lead.Product_Interested__c == null ? '-' : lead.Product_Interested__c);
        Map<String, Schema.SObjectField> leadFields = Schema.SObjectType.Lead.fields.getMap();
        for (String f : QUESTION_FIELDS) {
            description += '\n' + leadFields.get(f).getDescribe().getLabel() + ': ' + lead.get(f);
        }
        Task t = new Task(
            Subject = ('Follow up WhatsApp lead - ' + name).abbreviate(255),
            WhoId = lead.Id,
            OwnerId = assignee,
            ActivityDate = Date.today().addDays(dueIn),
            Priority = 'High',
            Status = 'Not Started',
            Description = description
        );
        insert t;
        update new Lead(Id = lead.Id, WhatsApp_Task_Created__c = true);
        lead.WhatsApp_Task_Created__c = true;

        notify(new Set<String>{ lead.OwnerId }, lead.Id,
            'WhatsApp lead qualified: ' + name,
            'All 5 questions answered. Follow-up Task created.');
        return t.Id;
    }

    /** Random active internal user whose profile is in the comma-separated list. */
    @TestVisible
    private static Id randomUser(String profileNames) {
        if (String.isBlank(profileNames)) {
            return null;
        }
        Set<String> profiles = new Set<String>();
        for (String p : profileNames.split(',')) {
            if (String.isNotBlank(p)) {
                profiles.add(p.trim());
            }
        }
        List<User> users = [
            SELECT Id FROM User
            WHERE IsActive = TRUE AND Profile.Name IN :profiles AND UserType = 'Standard'
            LIMIT 1000
        ];
        if (users.isEmpty()) {
            return null;
        }
        Integer i = Math.mod(Math.abs(Crypto.getRandomInteger()), users.size());
        return users[i].Id;
    }

    // ---------------------------------------------------------------- handover / new_message

    private static Map<String, Object> handover(String phone) {
        Lead lead = requireLead(phone);
        if (lead.Chat_Mode__c != 'Agent') {
            update new Lead(Id = lead.Id, Chat_Mode__c = 'Agent');
        }
        String name = ((String.isBlank(lead.FirstName) ? '' : lead.FirstName + ' ') + lead.LastName).trim();
        notify(new Set<String>{ lead.OwnerId }, lead.Id,
            'WhatsApp chat needs an agent: ' + name,
            'The bot handed over the conversation with ' + phone + '.');
        return new Map<String, Object>{ 'leadId' => lead.Id, 'chatMode' => 'Agent' };
    }

    private static Map<String, Object> newMessage(String phone, Map<String, Object> p) {
        Lead lead = requireLead(phone);
        Datetime at = Datetime.now();
        String ts = str(p, 'timestamp');
        if (String.isNotBlank(ts)) {
            try {
                at = ts.isNumeric() ? Datetime.newInstance(Long.valueOf(ts) * 1000) : (Datetime) JSON.deserialize('"' + ts + '"', Datetime.class);
            } catch (Exception e) {
                at = Datetime.now();
            }
        }
        update new Lead(Id = lead.Id, Last_WhatsApp_Message_At__c = at);
        return new Map<String, Object>{ 'leadId' => lead.Id, 'chatMode' => lead.Chat_Mode__c };
    }

    // ---------------------------------------------------------------- helpers

    private static Lead requireLead(String phone) {
        Lead l = findLead(phone);
        if (l == null) {
            throw fail(404, 'No open Lead found for ' + phone + '. Send lead_update first.');
        }
        return l;
    }

    /**
     * Open (not converted) Lead matched ONLY by WhatsApp_Number__c (Phone/MobilePhone are ignored).
     * The field is unique, so there is at most one Lead per number, whatever its record type; new
     * Leads are created as the configured record type (Franchise Lead). The trigger stores the
     * number normalized (+91...); the variants also catch numbers typed by hand before the trigger.
     */
    @TestVisible
    private static Lead findLead(String phone) {
        String digits = phone.replaceAll('[^0-9]', '');
        String local10 = digits.length() > 10 ? digits.right(10) : digits;
        String cc = digits.length() > 10 ? digits.left(digits.length() - 10) : '';
        String split = local10.length() == 10 ? local10.left(5) + ' ' + local10.right(5) : local10;
        Set<String> variants = new Set<String>{
            phone, digits, local10, '+' + digits, '0' + local10, split, '0' + split,
            '+' + cc + ' ' + local10, '+' + cc + '-' + local10, '+' + cc + ' ' + split,
            cc + ' ' + local10, cc + local10
        };
        List<Lead> found = [
            SELECT Id, OwnerId, FirstName, LastName, Email, Company, MobilePhone, Phone,
                   WhatsApp_Number__c, Product_Interested__c, Chat_Mode__c, WhatsApp_Task_Created__c,
                   Question_1__c, Question_2__c, Question_3__c, Question_4__c, Question_5__c,
                   AI_Lead_Summary__c
            FROM Lead
            WHERE IsConverted = FALSE
              AND WhatsApp_Number__c IN :variants
            ORDER BY CreatedDate DESC
            LIMIT 20
        ];
        for (Lead l : found) {
            if (l.WhatsApp_Number__c == phone) {
                return l;
            }
        }
        return found.isEmpty() ? null : found[0];
    }

    /** Keeps digits and a leading '+'. A bare 10-digit number is treated as Indian (+91). */
    public static String normalizePhone(String raw) {
        if (String.isBlank(raw)) {
            return null;
        }
        String digits = raw.replaceAll('[^0-9]', '');
        if (String.isBlank(digits)) {
            return null;
        }
        if (raw.trim().startsWith('+')) {
            return '+' + digits;
        }
        if (digits.startsWith('00')) {
            return '+' + digits.substring(2);
        }
        if (digits.length() == 11 && digits.startsWith('0')) {
            digits = digits.substring(1);
        }
        if (digits.length() == 10) {
            return '+91' + digits;
        }
        return '+' + digits;
    }

    private static Id defaultOwnerId(WhatsApp_Config__mdt cfg) {
        if (String.isBlank(cfg.Default_Lead_Owner_Username__c)) {
            return null;
        }
        List<User> u = [SELECT Id FROM User WHERE Username = :cfg.Default_Lead_Owner_Username__c AND IsActive = TRUE LIMIT 1];
        return u.isEmpty() ? null : u[0].Id;
    }

    private static Id recordTypeId(String developerName) {
        if (String.isBlank(developerName)) {
            return null;
        }
        Schema.RecordTypeInfo rt = Schema.SObjectType.Lead.getRecordTypeInfosByDeveloperName().get(developerName);
        return rt == null || !rt.isAvailable() ? null : rt.getRecordTypeId();
    }

    private static void notify(Set<String> recipients, Id targetId, String title, String body) {
        try {
            List<CustomNotificationType> types = [
                SELECT Id FROM CustomNotificationType WHERE DeveloperName = :NOTIFICATION_TYPE LIMIT 1
            ];
            if (types.isEmpty()) {
                return;
            }
            Messaging.CustomNotification n = new Messaging.CustomNotification();
            n.setNotificationTypeId(types[0].Id);
            n.setTitle(title.abbreviate(250));
            n.setBody(body.abbreviate(750));
            n.setTargetId(targetId);
            n.send(recipients);
        } catch (Exception e) {
            // A failed notification must never block the Lead update.
            System.debug(LoggingLevel.WARN, 'WhatsApp notification failed: ' + e.getMessage());
        }
    }

    private static String str(Map<String, Object> m, String key) {
        if (m == null || !m.containsKey(key) || m.get(key) == null) {
            return null;
        }
        String s = String.valueOf(m.get(key)).trim();
        return String.isBlank(s) ? null : s;
    }
}
