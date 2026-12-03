public class DocGenerator {
    // @InvocableMethod(label='Fetch Quote PDF' category='Quote')
    // public static List<String> getQuotePDF(List<Id> quoteIds) {
    @AuraEnabled
    public static String getQuotePDF(List<Id> quoteIds) {
        Id quoteId = quoteIds[0];
        Quote q = [SELECT Name, QuoteNumber, Account.BillingAddress, Account.Name, BillingName, BillingAddress, ShippingName, ShippingAddress, Subtotal, Discount, ShippingHandling, CGST__c, SGST__c, IGST__c, Tax, GrandTotal, TotalPrice FROM Quote WHERE Id = :quoteId];
        List<QuoteLineItem> qli = [SELECT Id, QuoteId, Product2.Name, UnitPrice, Quantity, Discount, Subtotal, TotalPrice FROM QuoteLineItem WHERE QuoteId = :quoteId];
        
        system.debug(qli);
        
        Map<String, Object> reqBody = new Map<String, Object>();
        
        reqBody.put('quote', q);
        reqBody.put('quoteProducts', qli);
        
        String reqBodyString = JSON.serialize(reqBody);
        
        // return DocGeneratorHelper.generatePDF(reqBodyString, '/quote/generate');
        
        return reqBodyString;
    }
}