public class DocGeneratorOrder {
    @AuraEnabled
    public static String getOrderPDF(List<Id> orderIds) {
        Id orderId = orderIds[0];
        Order ord = [SELECT Name, Account.Name, Account.BillingAddress, BillingAddress, OpportunityId FROM Order WHERE Id = :orderId];
        
        if(String.isBlank(ord.OpportunityId)){
            system.debug('The order has no related opportunity!');
            return 'OPP_NOT_FOUND';
        }
        
        String opportunityId = ord.OpportunityId;
        Opportunity opp = [Select SyncedQuote.BillingName, SyncedQuote.BillingAddress, SyncedQuote.ShippingName, SyncedQuote.ShippingAddress, Subtotal__c, Shipping_And_Handling__c, Discount__c, Tax_Percent__c, Tax__c, Grand_Total__c from Opportunity where Id = :opportunityId];
        
        List<OpportunityLineItem> oli = [SELECT Product2.Name, Quantity, UnitPrice, TotalPrice FROM OpportunityLineItem WHERE OpportunityId = :opportunityId];
        // system.debug(oli);
        
        Map<String, Object> reqBody = new Map<String, Object>();
        
        reqBody.put('order', new Map<String, Object>{
            'Name' => ord.Name,
                'Account__r' => new Map<String, Object>{
                    'Name' => ord.Account.Name,
                    'BillingAddress' => ord.Account.BillingAddress
                },
                            'Total_Amount__c' => opp.Subtotal__c,
                            'Discount__c' => opp.Discount__c,
                            'Grand_Total__c' => opp.Grand_Total__c,
                            'Address__c' => ord.BillingAddress,
                            'Tax_Percent__c' => opp.Tax_Percent__c,
                            'Tax__c' => opp.Tax__c
                            });
        
        List<Object> orderProducts = new List<Object>();
        
        for (OpportunityLineItem item : oli) {
            orderProducts.add(new Map<String, Object>{
                'Product__r' => new Map<String, Object>{
                    'Name' => item.Product2.Name
                        },
                            'Quantity__c' => item.Quantity,
                            'Unit_Price__c' => item.UnitPrice,
                            'Total_Price__c' => item.Quantity * item.UnitPrice
                            });
        }
        
        reqBody.put('orderProducts', orderProducts);
        
        String reqBodyString = JSON.serialize(reqBody);
        
        // return DocGeneratorHelper.generatePDF(reqBodyString, '/invoice/generate');
        return reqBodyString;
    }
}