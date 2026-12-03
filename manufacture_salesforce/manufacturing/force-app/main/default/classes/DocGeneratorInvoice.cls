public class DocGeneratorInvoice {
    // @InvocableMethod(label='Fetch Invoice PDF' category='Invoice')
    // public static List<String> getInvoicePDF(List<Id> invoiceIds) {
    @AuraEnabled
    public static String getInvoicePDF(List<Id> invoiceIds) {
        Id invoiceId = invoiceIds[0];
        Invoice__c i = [SELECT Name, Account__r.Name, Account__r.BillingAddress, Account__r.ShippingAddress, Opportunity__c, Invoice_Date__c, Due_Date__c, PO_Number__c FROM Invoice__c WHERE Id = :invoiceId];
        
        if(String.isBlank(i.Opportunity__c)){
            system.debug('The invoice have no related opportunity!');
            // return new List<String>{ 'No opportunity record found for the invoice!' };
            return 'OPP_NOT_FOUND';
        }
        
        String opportunityId = i.Opportunity__c;
        Opportunity opp = [Select SyncedQuote.BillingName, SyncedQuote.BillingAddress, SyncedQuote.ShippingName, SyncedQuote.ShippingAddress, Subtotal__c, Shipping_And_Handling__c, Discount__c, Tax_Percent__c, Tax__c, Grand_Total__c from Opportunity where Id = :opportunityId];

        /*
        Opportunity opp = [Select SyncedQuoteId from Opportunity where Id = :opportunityId];
        
        if(String.isBlank(opp.SyncedQuoteId)){
            system.debug('No quote is synced with opportunity!');
            return new List<String> { 'First sync a quote with opportunity to create invoice.' };
        }
        
        String quoteId = opp.SyncedQuoteId;
        List<QuoteLineItem> qli = [SELECT Id, QuoteId, Product2.Name, UnitPrice, Quantity, Discount, Subtotal, TotalPrice FROM QuoteLineItem WHERE QuoteId = :quoteId];
        */
        
        List<OpportunityLineItem> oli = [SELECT Product2.Name, Quantity, UnitPrice, TotalPrice FROM OpportunityLineItem WHERE OpportunityId = :opportunityId];
        // system.debug(oli);
        
        Map<String, Object> reqBody = new Map<String, Object>();
        
        reqBody.put('invoice', i);
        reqBody.put('invoiceProducts', oli);
        reqBody.put('opportunity', opp);
        
        String reqBodyString = JSON.serialize(reqBody);
        
        // return DocGeneratorHelper.generatePDF(reqBodyString, '/invoice/generate');
        return reqBodyString;
    }
}