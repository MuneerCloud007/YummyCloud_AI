@IsTest
private class WhatsAppInboundAPITest {

    private static final String PHONE = '+919876543210';

    private static WhatsApp_Config__mdt config(Boolean hmac) {
        WhatsApp_Config__mdt c = new WhatsApp_Config__mdt(
            DeveloperName = 'Default',
            Default_Lead_Owner_Username__c = UserInfo.getUserName(),
            Task_Assignee_Profile__c = 'System Administrator, System Administrator Copy',
            Lead_Record_Type__c = 'Franchise_Lead',
            Lead_Source__c = 'WhatsApp',
            Shared_Secret__c = 'test-secret',
            HMAC_Enabled__c = hmac,
            Task_Due_In_Days__c = 1
        );
        WhatsAppConfig.testOverride = c;
        return c;
    }

    private static Id rt(String developerName) {
        return Schema.SObjectType.Lead.getRecordTypeInfosByDeveloperName().get(developerName).getRecordTypeId();
    }

    private static Map<String, Object> call(Map<String, Object> payload, Map<String, String> headers) {
        return callRaw(JSON.serialize(payload), headers);
    }

    private static Map<String, Object> callRaw(String body, Map<String, String> headers) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/whatsapp/inbound';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(body);
        if (headers != null) {
            for (String k : headers.keySet()) {
                req.addHeader(k, headers.get(k));
            }
        }
        RestContext.request = req;
        RestContext.response = new RestResponse();
        WhatsAppInboundAPI.doPost();
        Map<String, Object> out = (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
        out.put('_status', RestContext.response.statusCode);
        return out;
    }

    private static Map<String, Object> leadUpdate(Map<String, Object> extra) {
        Map<String, Object> p = new Map<String, Object>{ 'event' => 'lead_update', 'phone' => PHONE };
        p.putAll(extra);
        return WhatsAppLeadService.handle(p);
    }

    private static Map<String, Object> service(Map<String, Object> p) {
        return WhatsAppLeadService.handle(p);
    }

    private static Map<String, Object> allAnswers() {
        return new Map<String, Object>{ 'q1' => 'A1', 'q2' => 'A2', 'q3' => 'A3', 'q4' => 'A4', 'q5' => 'A5' };
    }

    @IsTest
    static void createsNewLeadWithDefaults() {
        config(false);
        Test.startTest();
        Map<String, Object> out = leadUpdate(new Map<String, Object>{
            'name' => 'Ravi Kumar', 'product' => 'Oven X', 'answers' => new Map<String, Object>{ 'q1' => 'Yes' }
        });
        Test.stopTest();

        Assert.areEqual(true, out.get('created'));
        Assert.isNull(out.get('taskId'), 'No Task until all 5 answers exist');
        Lead l = [SELECT FirstName, LastName, OwnerId, LeadSource, RecordType.DeveloperName, WhatsApp_Number__c,
                         Product_Interested__c, Question_1__c, Chat_Mode__c, Company FROM Lead];
        Assert.areEqual('Ravi', l.FirstName);
        Assert.areEqual('Kumar', l.LastName);
        Assert.areEqual(UserInfo.getUserId(), l.OwnerId);
        Assert.areEqual('WhatsApp', l.LeadSource);
        Assert.areEqual('Franchise_Lead', l.RecordType.DeveloperName);
        Assert.areEqual(PHONE, l.WhatsApp_Number__c);
        Assert.areEqual('Oven X', l.Product_Interested__c);
        Assert.areEqual('Yes', l.Question_1__c);
        Assert.areEqual('Bot', l.Chat_Mode__c);
        Assert.areEqual('Ravi Kumar', l.Company);
    }

    @IsTest
    static void fillsOnlyEmptyFieldsOnExistingLead() {
        config(false);
        insert new Lead(LastName = 'Sharma', Company = 'Acme', WhatsApp_Number__c = '98765 43210',
                        RecordTypeId = rt('Franchise_Lead'), Product_Interested__c = 'Original', Question_1__c = 'Keep');
        Test.startTest();
        Map<String, Object> out = leadUpdate(new Map<String, Object>{
            'name' => 'Other Name', 'product' => 'New', 'answers' => new Map<String, Object>{ 'q1' => 'Overwrite?', 'q2' => 'Filled' }
        });
        Test.stopTest();

        Assert.areEqual(false, out.get('created'));
        Lead l = [SELECT LastName, Company, Product_Interested__c, Question_1__c, Question_2__c, WhatsApp_Number__c FROM Lead];
        Assert.areEqual('Sharma', l.LastName);
        Assert.areEqual('Acme', l.Company);
        Assert.areEqual('Original', l.Product_Interested__c);
        Assert.areEqual('Keep', l.Question_1__c);
        Assert.areEqual('Filled', l.Question_2__c);
        Assert.areEqual(PHONE, l.WhatsApp_Number__c, 'Typed number was normalized by the trigger and matched');
    }

    @IsTest
    static void phoneOnlyLeadGetsNameLater() {
        config(false);
        leadUpdate(new Map<String, Object>());
        Lead before = [SELECT LastName FROM Lead];
        Assert.areEqual(PHONE, before.LastName);

        leadUpdate(new Map<String, Object>{ 'name' => 'Meena' });
        Assert.areEqual('Meena', [SELECT LastName FROM Lead].LastName);
    }

    @IsTest
    static void createsTaskOnceWhenAllAnswered() {
        config(false);
        Test.startTest();
        Map<String, Object> first = leadUpdate(new Map<String, Object>{ 'name' => 'Asha', 'answers' => allAnswers() });
        Map<String, Object> second = leadUpdate(new Map<String, Object>{ 'answers' => allAnswers() });
        Test.stopTest();

        Assert.isNotNull(first.get('taskId'));
        Assert.isNull(second.get('taskId'));
        List<Task> tasks = [SELECT OwnerId, Owner.Profile.Name, Priority, ActivityDate, WhoId, Description FROM Task WHERE Subject LIKE 'Follow up WhatsApp lead%'];
        Assert.areEqual(1, tasks.size());
        Assert.isTrue([SELECT Profile.Name FROM User WHERE Id = :tasks[0].OwnerId].Profile.Name.startsWith('System Administrator'));
        Assert.areEqual('High', tasks[0].Priority);
        Assert.areEqual(Date.today().addDays(1), tasks[0].ActivityDate);
        Assert.isTrue(tasks[0].Description.contains(Schema.SObjectType.Lead.fields.Question_5__c.getLabel() + ': A5'));
        Assert.isTrue([SELECT WhatsApp_Task_Created__c FROM Lead].WhatsApp_Task_Created__c);
    }

    @IsTest
    static void taskFallsBackToOwnerWhenProfileHasNoUsers() {
        WhatsApp_Config__mdt c = config(false);
        c.Task_Assignee_Profile__c = 'No Such Profile';
        leadUpdate(new Map<String, Object>{ 'answers' => allAnswers() });
        Assert.areEqual(UserInfo.getUserId(), [SELECT OwnerId FROM Task WHERE Subject LIKE 'Follow up WhatsApp lead%'].OwnerId);
    }

    @IsTest
    static void handoverAndNewMessage() {
        config(false);
        leadUpdate(new Map<String, Object>{ 'name' => 'Vik' });

        Map<String, Object> h = service(new Map<String, Object>{ 'event' => 'handover', 'phone' => '98765 43210' });
        Assert.areEqual('Agent', h.get('chatMode'));
        Assert.areEqual('Agent', [SELECT Chat_Mode__c FROM Lead].Chat_Mode__c);

        service(new Map<String, Object>{ 'event' => 'new_message', 'phone' => PHONE, 'timestamp' => '1700000000' });
        Assert.areEqual(Datetime.newInstance(1700000000000L), [SELECT Last_WhatsApp_Message_At__c FROM Lead].Last_WhatsApp_Message_At__c);

        service(new Map<String, Object>{ 'event' => 'new_message', 'phone' => PHONE, 'timestamp' => '2026-01-02T03:04:05Z' });
        Assert.areEqual(Datetime.newInstanceGmt(2026, 1, 2, 3, 4, 5), [SELECT Last_WhatsApp_Message_At__c FROM Lead].Last_WhatsApp_Message_At__c);
    }

    @IsTest
    static void serviceRejectsBadInput() {
        config(false);
        for (Map<String, Object> p : new List<Map<String, Object>>{
            new Map<String, Object>{ 'phone' => PHONE },
            new Map<String, Object>{ 'event' => 'lead_update' },
            new Map<String, Object>{ 'event' => 'nope', 'phone' => PHONE },
            new Map<String, Object>{ 'event' => 'handover', 'phone' => PHONE }
        }) {
            try {
                service(p);
                Assert.fail('Expected an error for ' + p);
            } catch (WhatsAppLeadService.InboundException e) {
                Assert.isTrue(e.statusCode == 400 || e.statusCode == 404);
            }
        }
    }

    @IsTest
    static void endpointProcessesImmediately() {
        config(false);
        Map<String, Object> a = call(new Map<String, Object>{
            'event' => 'lead_update', 'phone' => '98765 43210', 'name' => 'Api Test', 'answers' => allAnswers() }, null);
        Assert.areEqual(200, a.get('_status'), String.valueOf(a));
        Assert.areEqual(true, a.get('success'));
        Assert.areEqual(true, a.get('created'));
        Assert.isNotNull(a.get('leadId'));
        Assert.isNotNull(a.get('taskId'));

        Map<String, Object> b = call(new Map<String, Object>{ 'event' => 'handover', 'phone' => PHONE }, null);
        Assert.areEqual(200, b.get('_status'));
        Assert.areEqual('Agent', [SELECT Chat_Mode__c FROM Lead].Chat_Mode__c);
    }

    @IsTest
    static void databaseErrorReturns400() {
        config(false);
        Map<String, Object> out = call(new Map<String, Object>{ 'event' => 'lead_update', 'phone' => PHONE, 'email' => 'not-an-email' }, null);
        Assert.areEqual(400, out.get('_status'));
        Assert.areEqual(false, out.get('success'));
        Assert.areEqual(0, [SELECT COUNT() FROM Lead]);
    }

    @IsTest
    static void rejectsBadRequests() {
        config(false);
        Assert.areEqual(400, callRaw('not json', null).get('_status'));
        Assert.areEqual(400, call(new Map<String, Object>{ 'phone' => PHONE }, null).get('_status'));
        Assert.areEqual(400, call(new Map<String, Object>{ 'event' => 'lead_update' }, null).get('_status'));
        Map<String, Object> unknown = call(new Map<String, Object>{ 'event' => 'nope', 'phone' => PHONE }, null);
        Assert.areEqual(400, unknown.get('_status'));
        Assert.areEqual(false, unknown.get('success'));
        Assert.areEqual(404, call(new Map<String, Object>{ 'event' => 'handover', 'phone' => PHONE }, null).get('_status'));
    }

    @IsTest
    static void hmacValidation() {
        config(true);
        String body = JSON.serialize(new Map<String, Object>{ 'event' => 'lead_update', 'phone' => PHONE });
        String ts = String.valueOf(Datetime.now().getTime() / 1000);
        String good = WhatsAppInboundAPI.sign(ts, body, 'test-secret');

        Assert.areEqual(200, callRaw(body, new Map<String, String>{ 'X-Timestamp' => ts, 'X-Signature' => good }).get('_status'));
        Assert.areEqual(401, callRaw(body, new Map<String, String>{ 'X-Timestamp' => ts, 'X-Signature' => 'bad' }).get('_status'));
        Assert.areEqual(401, callRaw(body, null).get('_status'));
        Assert.areEqual(401, callRaw(body, new Map<String, String>{ 'X-Timestamp' => 'abc', 'X-Signature' => good }).get('_status'));
        String old = String.valueOf(Datetime.now().getTime() / 1000 - 3600);
        Assert.areEqual(401, callRaw(body, new Map<String, String>{
            'X-Timestamp' => old, 'X-Signature' => WhatsAppInboundAPI.sign(old, body, 'test-secret') }).get('_status'));
    }

    @IsTest
    static void triggerNormalizesWhatsAppNumberAndMatches() {
        config(false);
        insert new Lead(LastName = 'Manual', Company = 'Acme', WhatsApp_Number__c = '+91 98765-43210', RecordTypeId = rt('Franchise_Lead'));
        Assert.areEqual(PHONE, [SELECT WhatsApp_Number__c FROM Lead].WhatsApp_Number__c);
        Map<String, Object> out = leadUpdate(new Map<String, Object>{ 'answers' => new Map<String, Object>{ 'q1' => 'Pune' } });
        Assert.areEqual(false, out.get('created'), 'Hand-made Lead must be matched, not duplicated');
        Assert.areEqual(1, [SELECT COUNT() FROM Lead]);
    }

    @IsTest
    static void ignoresPhoneAndMobilePhone() {
        config(false);
        insert new Lead(LastName = 'PhoneOnly', Company = 'Acme', Phone = '+91 98765 43210', MobilePhone = '9876543210',
                        RecordTypeId = rt('Franchise_Lead'));
        Map<String, Object> out = leadUpdate(new Map<String, Object>{ 'answers' => new Map<String, Object>{ 'q2' => 'B' } });
        Assert.areEqual(true, out.get('created'), 'Only WhatsApp_Number__c identifies the Lead');
        Assert.areEqual(2, [SELECT COUNT() FROM Lead]);
        Assert.isNull([SELECT Question_2__c FROM Lead WHERE LastName = 'PhoneOnly'].Question_2__c);
        Assert.areEqual('Franchise_Lead', [SELECT RecordType.DeveloperName FROM Lead WHERE Id = :(Id) out.get('leadId')].RecordType.DeveloperName);
    }

    @IsTest
    static void whatsAppNumberIsUniqueAcrossRecordTypes() {
        config(false);
        insert new Lead(LastName = 'OtherType', Company = 'Acme', WhatsApp_Number__c = PHONE, RecordTypeId = rt('B2B_Lead'));
        Map<String, Object> out = leadUpdate(new Map<String, Object>{ 'answers' => new Map<String, Object>{ 'q2' => 'B' } });
        Assert.areEqual(false, out.get('created'), 'The number already belongs to a Lead: update it, never duplicate');
        Assert.areEqual(1, [SELECT COUNT() FROM Lead]);
    }

    @IsTest
    static void savesSummaryAndKeepsRealName() {
        config(false);
        leadUpdate(new Map<String, Object>{ 'name' => 'Asha Rao' });
        Test.startTest();
        Map<String, Object> out = leadUpdate(new Map<String, Object>{
            'name' => 'Someone Else', 'summary' => 'Wants a cloud kitchen in Pune.'
        });
        Test.stopTest();
        Lead l = [SELECT FirstName, LastName, AI_Lead_Summary__c FROM Lead];
        Assert.areEqual('Asha', l.FirstName);
        Assert.areEqual('Rao', l.LastName, 'A real name is never overwritten');
        Assert.areEqual('Wants a cloud kitchen in Pune.', l.AI_Lead_Summary__c);
        Assert.isTrue(((List<Object>) out.get('updatedFields')).contains('AI_Lead_Summary__c'));
    }

    @IsTest
    static void companySwitchesFromPhoneToName() {
        config(false);
        leadUpdate(new Map<String, Object>());
        Assert.areEqual(PHONE, [SELECT Company FROM Lead].Company);
        leadUpdate(new Map<String, Object>{ 'name' => 'Asha Rao' });
        Assert.areEqual('Asha Rao', [SELECT Company FROM Lead].Company);
    }

    @IsTest
    static void normalizesPhones() {
        Assert.areEqual('+919876543210', WhatsAppLeadService.normalizePhone('98765 43210'));
        Assert.areEqual('+919876543210', WhatsAppLeadService.normalizePhone('09876543210'));
        Assert.areEqual('+919876543210', WhatsAppLeadService.normalizePhone('+91 98765-43210'));
        Assert.areEqual('+14155550100', WhatsAppLeadService.normalizePhone('0014155550100'));
        Assert.areEqual('+919876543210', WhatsAppLeadService.normalizePhone('919876543210'));
        Assert.isNull(WhatsAppLeadService.normalizePhone('abc'));
        Assert.isNull(WhatsAppLeadService.normalizePhone(null));
    }

    @IsTest
    static void usesDeployedConfig() {
        WhatsApp_Config__mdt c = WhatsAppConfig.get();
        Assert.isNotNull(c);
    }
}
