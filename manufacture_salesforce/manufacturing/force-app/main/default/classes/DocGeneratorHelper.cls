public class DocGeneratorHelper {
    public static String BASE_URL = 'https://salesforce-demo-function-app-baagf8g4gabwe9gw.westus2-01.azurewebsites.net/api';
    
    @AuraEnabled
    public static List<String> generatePDF(String reqBody, String endpoint){
        if(String.isBlank(reqBody) || String.isBlank(endpoint)){
            system.debug('Required fields missing!');
            return null;
        }
        
        HttpRequest req = new HttpRequest();
        req.setEndpoint(BASE_URL+endpoint);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setBody(reqBody);
        req.setTimeout(120000);
        
        Http http = new Http();
        HttpResponse res = http.send(req);
        
        system.debug(endpoint + ' In DocGenerator apex class, status code is '+ res.getStatusCode());
        
        if (res.getStatusCode() == 200) {
            String responseBody = res.getBody();
            
            Map<String, Object> jsonMap = (Map<String, Object>) JSON.deserializeUntyped(responseBody);
            String pureBase64 = (String) jsonMap.get('base64Data');
            String fileName = (String) jsonMap.get('fileName');
            
            /*
ContentVersion cv = new ContentVersion();
cv.VersionData = EncodingUtil.base64Decode(pureBase64); // This is the key line
cv.Title = fileName;
cv.PathOnClient = fileName;
insert cv;

// Get the ContentDocumentId to create a preview link
cv = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id];
return new List<String>{'/lightning/r/ContentDocument/' + cv.ContentDocumentId + '/view'};
*/
            return new List<String>{ pureBase64 };
                }
        return new List<String> { 'Error while generating pdf. Please try again later!' };
    }
}