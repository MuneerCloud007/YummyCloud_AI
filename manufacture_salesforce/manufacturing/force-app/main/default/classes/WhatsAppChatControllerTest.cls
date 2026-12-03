@IsTest
private class WhatsAppChatControllerTest {

    private class NodeMock implements HttpCalloutMock {
        Integer status;
        String body;
        HttpRequest last;
        NodeMock(Integer status, String body) {
            this.status = status;
            this.body = body;
        }
        public HttpResponse respond(HttpRequest req) {
            last = req;
            lastRequest = req;
            HttpResponse r = new HttpResponse();
            r.setStatusCode(status);
            r.setBody(body);
            return r;
        }
    }
    private static HttpRequest lastRequest;

    @TestSetup
    static void setup() {
        insert new Lead(LastName = 'Chat', Company = 'Test', WhatsApp_Number__c = '+919876543210', Chat_Mode__c = 'Bot',
                        Question_1__c = 'A', Question_2__c = 'B', Question_3__c = 'C', Question_4__c = 'D', Question_5__c = 'E');
        insert new Lead(LastName = 'Mobile', Company = 'Test', MobilePhone = '98765 11111');
        insert new Lead(LastName = 'NoPhone', Company = 'Test');
    }

    private static Id lead(String name) {
        return [SELECT Id FROM Lead WHERE LastName = :name].Id;
    }

    private static void mock(Integer status, Map<String, Object> body) {
        Test.setMock(HttpCalloutMock.class, new NodeMock(status, JSON.serialize(body)));
    }

    @IsTest
    static void getChatReturnsMessagesAndSyncsMode() {
        mock(200, new Map<String, Object>{
            'success' => true, 'mode' => 'human', 'hasMore' => false, 'canSendFreeText' => true,
            'messages' => new List<Object>{ new Map<String, Object>{ 'id' => '1', 'sender' => 'user', 'text' => 'Hi' } }
        });
        Test.startTest();
        Map<String, Object> res = WhatsAppChatController.getChat(lead('Chat'), '2026-12-03T10:00:00Z');
        Test.stopTest();
        Assert.areEqual(1, ((List<Object>) res.get('messages')).size());
        Assert.areEqual('Agent', res.get('chatMode'));
        Assert.areEqual('Agent', [SELECT Chat_Mode__c FROM Lead WHERE LastName = 'Chat'].Chat_Mode__c);
        Assert.isTrue(lastRequest.getEndpoint().contains('/api/v1/salesforce/messages?phone=%2B919876543210'));
        Assert.isTrue(lastRequest.getEndpoint().contains('&before='));
        Assert.areEqual('true', lastRequest.getHeader('ngrok-skip-browser-warning'));
    }

    @IsTest
    static void usesMobilePhoneWhenNoWhatsAppNumber() {
        mock(200, new Map<String, Object>{ 'success' => true, 'mode' => 'ai', 'messages' => new List<Object>() });
        Test.startTest();
        WhatsAppChatController.getChat(lead('Mobile'), null);
        Test.stopTest();
        Assert.isTrue(lastRequest.getEndpoint().contains('phone=%2B919876511111'));
    }

    @IsTest
    static void sendMessagePostsAgentInfo() {
        mock(200, new Map<String, Object>{ 'success' => true, 'messageId' => 'm1', 'status' => 'sent' });
        Test.startTest();
        Map<String, Object> res = WhatsAppChatController.sendMessage(lead('Chat'), '  Hello  ');
        Test.stopTest();
        Assert.areEqual('m1', res.get('messageId'));
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(lastRequest.getBody());
        Assert.areEqual('Hello', sent.get('text'));
        Assert.areEqual('+919876543210', sent.get('phone'));
        Assert.areEqual(UserInfo.getName(), sent.get('agentName'));
        Assert.areEqual('POST', lastRequest.getMethod());
    }

    @IsTest
    static void setModeTakesOver() {
        mock(200, new Map<String, Object>{ 'success' => true, 'mode' => 'human' });
        Test.startTest();
        Map<String, Object> res = WhatsAppChatController.setMode(lead('Chat'), 'Agent', null);
        Test.stopTest();
        Assert.areEqual('Agent', res.get('chatMode'));
        Assert.areEqual('Agent', [SELECT Chat_Mode__c FROM Lead WHERE LastName = 'Chat'].Chat_Mode__c);
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(lastRequest.getBody());
        Assert.areEqual('human', sent.get('mode'));
        Assert.areEqual('Taken over from Salesforce', sent.get('reason'));
    }

    @IsTest
    static void takeOverBlockedUntilAllFiveAnswered() {
        update new Lead(Id = lead('Chat'), Question_5__c = null);
        mock(200, new Map<String, Object>{ 'success' => true, 'mode' => 'human' });
        try {
            WhatsAppChatController.setMode(lead('Chat'), 'Agent', null);
            Assert.fail('Expected take over to be refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('4/5'), e.getMessage());
        }
        Assert.isNull(lastRequest, 'Node must not be called');
        Assert.areEqual('Bot', [SELECT Chat_Mode__c FROM Lead WHERE LastName = 'Chat'].Chat_Mode__c);
    }

    @IsTest
    static void setModeHandsBack() {
        update new Lead(Id = lead('Chat'), Chat_Mode__c = 'Agent');
        mock(200, new Map<String, Object>{ 'success' => true, 'mode' => 'ai' });
        Test.startTest();
        WhatsAppChatController.setMode(lead('Chat'), 'Bot', 'Done');
        Test.stopTest();
        Assert.areEqual('Bot', [SELECT Chat_Mode__c FROM Lead WHERE LastName = 'Chat'].Chat_Mode__c);
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(lastRequest.getBody());
        Assert.areEqual('ai', sent.get('mode'));
        Assert.areEqual('Done', sent.get('note'));
    }

    @IsTest
    static void markReadCallsNode() {
        mock(200, new Map<String, Object>{ 'success' => true, 'marked' => 2 });
        Test.startTest();
        Map<String, Object> res = WhatsAppChatController.markRead(lead('Chat'));
        Test.stopTest();
        Assert.areEqual(2, res.get('marked'));
        Assert.isTrue(lastRequest.getEndpoint().endsWith('/api/v1/salesforce/read'));
    }

    private static String errorOf(Integer status, Map<String, Object> body) {
        mock(status, body);
        try {
            WhatsAppChatController.sendMessage(lead('Chat'), 'Hi');
            return null;
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
    }

    @IsTest
    static void friendlyErrors() {
        Test.startTest();
        Assert.isTrue(errorOf(409, new Map<String, Object>{ 'error' => 'x', 'code' => 'not_human_mode' }).contains('Take over'));
        Assert.isTrue(errorOf(422, new Map<String, Object>{ 'error' => 'x', 'code' => 'outside_24h_window' }).contains('24 hours'));
        Assert.isTrue(errorOf(409, new Map<String, Object>{ 'error' => 'Held by Ravi', 'code' => 'held_by_other_agent' }).contains('Held by Ravi'));
        Assert.isTrue(errorOf(401, new Map<String, Object>{ 'error' => 'bad key' }).contains('API key'));
        Assert.isTrue(errorOf(502, new Map<String, Object>{ 'error' => 'down' }).contains('not reachable'));
        Assert.areEqual('Boom', errorOf(500, new Map<String, Object>{ 'error' => 'Boom' }));
        Test.setMock(HttpCalloutMock.class, new NodeMock(502, '<html>ngrok</html>'));
        try {
            WhatsAppChatController.markRead(lead('Chat'));
            Assert.fail('Expected error');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('HTTP 502'));
        }
        Test.stopTest();
    }

    @IsTest
    static void inputErrors() {
        for (Object[] c : new List<Object[]>{
            new Object[]{ 'send-blank' }, new Object[]{ 'bad-mode' }, new Object[]{ 'no-phone' }
        }) {
            try {
                String k = (String) c[0];
                if (k == 'send-blank') { WhatsAppChatController.sendMessage(lead('Chat'), ' '); }
                if (k == 'bad-mode') { WhatsAppChatController.setMode(lead('Chat'), 'X', null); }
                if (k == 'no-phone') { WhatsAppChatController.markRead(lead('NoPhone')); }
                Assert.fail('Expected error for ' + k);
            } catch (AuraHandledException e) {
                Assert.isNotNull(e.getMessage());
            }
        }
    }
}
