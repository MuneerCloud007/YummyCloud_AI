/**
 * ――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――
 * Class Name      : DocGeneratorAndEmailSender
 * Author          : <YourName>
 * Created Date    : Apr 28, 2026
 * Last Modified By: <YourName>
 * Last Modified On: Apr 28, 2026
 * Description     : This class implements for......
 *  
 * Change History  :
 *  Date          │   Author     │   Change
 * ――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――
 *  Apr 28, 2026  │ <YourName>   │ Initial version
 * ――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――――
 */

public class DocGeneratorAndEmailSender {

	@AuraEnabled
    public static String fetchPdfBase64() {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('https://345d-103-211-19-98.ngrok-free.app/getFile');
        req.setMethod('GET');
        req.setTimeout(30000);

        Http http = new Http();
        HttpResponse res = http.send(req);

        if (res.getStatusCode() == 200) {
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
            return (String) body.get('data');
        }
        throw new AuraHandledException('PDF service error: HTTP ' + res.getStatusCode() + ' — ' + res.getStatus());
    }

    @AuraEnabled(cacheable=true)
    public static Map<String, String> getPdfConfig() {
        Map<String, String> result = new Map<String, String>();
        List<PDF_Config__mdt> configs = [
            SELECT Email_Subject__c, Email_Body__c
            FROM PDF_Config__mdt
            WHERE DeveloperName = 'Default'
            LIMIT 1
        ];
        if (!configs.isEmpty()) {
            result.put('emailSubject', configs[0].Email_Subject__c != null ? configs[0].Email_Subject__c : '');
            result.put('emailBody', configs[0].Email_Body__c != null ? configs[0].Email_Body__c : '');
        }
        return result;
    }

    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getObjectFields(String objectName) {
        system.debug('Object name -> '+objectName);

        List<Map<String, String>> result = new List<Map<String, String>>();
        Set<Schema.DisplayType> excluded = new Set<Schema.DisplayType>{
            Schema.DisplayType.BASE64,
            Schema.DisplayType.ADDRESS,
            Schema.DisplayType.LOCATION,
            Schema.DisplayType.ANYTYPE
        };

		Map<String, Schema.SObjectField> fieldMap = new Map<String, Schema.SObjectField>();

		if(objectName=='Invoice__c') fieldMap = Schema.SObjectType.Invoice__c.fields.getMap();
		else if(objectName=='Quote') fieldMap = Schema.SObjectType.Quote.fields.getMap();
		else if(objectName=='Order') fieldMap = Schema.SObjectType.Order.fields.getMap();

        system.debug(fieldMap);
        
        for (String apiName : fieldMap.keySet()) {
            Schema.DescribeFieldResult f = fieldMap.get(apiName).getDescribe();
            if (excluded.contains(f.getType())) continue;
            Map<String, String> fieldInfo = new Map<String, String>();
            fieldInfo.put('apiName', f.getName());
            fieldInfo.put('label', f.getLabel());
            result.add(fieldInfo);
        }
        return result;
    }

    @AuraEnabled
    public static String resolveFileName(Id recordId, String template, String objectName) {
        system.debug('Object name -> '+ objectName);

        if (String.isBlank(template)) return 'Document';

        Pattern p = Pattern.compile('\\{([^}]+)\\}');
        Matcher m = p.matcher(template);
        Set<String> tokenSet = new Set<String>();
        while (m.find()) {
            tokenSet.add(m.group(1));
        }

        if (tokenSet.isEmpty()) return sanitize(template);

        // Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Manufacturing_Order__c.fields.getMap();
        
		Map<String, Schema.SObjectField> fieldMap = new Map<String, Schema.SObjectField>();

		if(objectName=='Invoice__c') fieldMap = Schema.SObjectType.Invoice__c.fields.getMap();
		else if(objectName=='Quote') fieldMap = Schema.SObjectType.Quote.fields.getMap();
		else if(objectName=='Order') fieldMap = Schema.SObjectType.Order.fields.getMap();

		List<String> validFields = new List<String>();
        for (String token : tokenSet) {
            if (fieldMap.containsKey(token.toLowerCase())) {
                validFields.add(token);
            }
        }

        String resolved = template;
        if (!validFields.isEmpty()) {
            String soql = 'SELECT ' + String.join(validFields, ', ') +
                          ' FROM ' + objectName + ' WHERE Id = :recordId LIMIT 1';

            system.debug('SOQL -> '+soql);

            SObject rec = Database.query(soql);
            for (String field : validFields) {
                Object val = rec.get(field);
                resolved = resolved.replace('{' + field + '}', val != null ? String.valueOf(val) : '');
            }
        }
        resolved = resolved.replaceAll('\\{[^}]*\\}', '');
        system.debug('File name -> '+resolved);
        return sanitize(resolved);
    }

    private static String sanitize(String s) {
        return s.replaceAll('[\\\\/:*?"<>|]', '_').trim();
    }

    @AuraEnabled
    public static void sendPdfEmail(Id recordId, String toAddresses, String subject, String body, String base64Data, String fileName) {
        List<String> recipients = new List<String>();
        for (String addr : toAddresses.split(',')) {
            String trimmed = addr.trim();
            if (String.isNotBlank(trimmed)) recipients.add(trimmed);
        }
        if (recipients.isEmpty()) throw new AuraHandledException('Please provide at least one recipient email address.');

        Messaging.EmailFileAttachment attachment = new Messaging.EmailFileAttachment();
        attachment.setFileName(fileName + '.pdf');
        attachment.setBody(EncodingUtil.base64Decode(base64Data));
        attachment.setContentType('application/pdf');

        Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
        email.setToAddresses(recipients);
        email.setSubject(subject);
        email.setPlainTextBody(body);
        email.setFileAttachments(new List<Messaging.EmailFileAttachment>{ attachment });
        email.setWhatId(recordId);
        email.setSaveAsActivity(true);

        Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ email });
    }

    @AuraEnabled
    public static String savePdfAndGetDocumentId(Id recordId, String base64Data, String fileName) {
        ContentVersion cv = new ContentVersion();
        cv.Title = fileName;
        cv.PathOnClient = fileName + '.pdf';
        cv.VersionData = EncodingUtil.base64Decode(base64Data);
        cv.IsMajorVersion = true;
        insert cv;

        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id LIMIT 1].ContentDocumentId;

        ContentDocumentLink cdl = new ContentDocumentLink();
        cdl.ContentDocumentId = docId;
        cdl.LinkedEntityId = recordId;
        cdl.ShareType = 'V';
        cdl.Visibility = 'AllUsers';
        insert cdl;

        return docId;
    }

    @AuraEnabled
    public static void savePdfToRecord(Id recordId, String base64Data, String fileName) {
        ContentVersion cv = new ContentVersion();
        cv.Title = fileName;
        cv.PathOnClient = fileName + '.pdf';
        cv.VersionData = EncodingUtil.base64Decode(base64Data);
        cv.IsMajorVersion = true;
        insert cv;

        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id LIMIT 1].ContentDocumentId;

        ContentDocumentLink cdl = new ContentDocumentLink();
        cdl.ContentDocumentId = docId;
        cdl.LinkedEntityId = recordId;
        cdl.ShareType = 'V';
        cdl.Visibility = 'AllUsers';
        insert cdl;
    }

}