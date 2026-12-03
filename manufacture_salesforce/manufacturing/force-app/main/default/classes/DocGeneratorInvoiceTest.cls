@isTest
private class DocGeneratorInvoiceTest {

    @TestSetup
    static void setupData() {
        Account acc = new Account(Name = 'Test Account');
        insert acc;

        Opportunity opp = new Opportunity(
            Name           = 'Test Opp',
            AccountId      = acc.Id,
            StageName      = 'Closed Won',
            CloseDate      = Date.today(),
            PO_Number__c   = 'TEST-PO-001'
        );
        insert opp;

        Invoice__c invWithOpp = new Invoice__c(
            Account__c      = acc.Id,
            Opportunity__c  = opp.Id,
            Invoice_Date__c = Date.today(),
            Due_Date__c     = Date.today().addDays(30)
        );
        insert invWithOpp;

        // FL_Invoice_Related_Opportunity only fires on Create, not Update.
        // Insert with an Opportunity to satisfy the flow, then clear it so
        // testGetInvoicePDF_NoOpportunity can test the OPP_NOT_FOUND path.
        Invoice__c invNoOpp = new Invoice__c(
            Account__c      = acc.Id,
            Opportunity__c  = opp.Id,
            Invoice_Date__c = Date.today(),
            Due_Date__c     = Date.today().addDays(30)
        );
        insert invNoOpp;
        invNoOpp.Opportunity__c = null;
        update invNoOpp;

        Product2 prod = new Product2(Name = 'Test Product', IsActive = true);
        insert prod;

        Id stdPricebookId = Test.getStandardPricebookId();

        PricebookEntry pbe = new PricebookEntry(
            Pricebook2Id = stdPricebookId,
            Product2Id   = prod.Id,
            UnitPrice    = 500.00,
            IsActive     = true
        );
        insert pbe;

        OpportunityLineItem oli = new OpportunityLineItem(
            OpportunityId    = opp.Id,
            PricebookEntryId = pbe.Id,
            Quantity         = 1,
            UnitPrice        = 500.00
        );
        insert oli;
    }

    @isTest
    static void testGetInvoicePDF_NoOpportunity() {
        Invoice__c inv = [SELECT Id FROM Invoice__c WHERE Opportunity__c = null LIMIT 1];
        Test.startTest();
        String result = DocGeneratorInvoice.getInvoicePDF(new List<Id>{ inv.Id });
        Test.stopTest();
        Assert.areEqual('OPP_NOT_FOUND', result, 'Should return OPP_NOT_FOUND when invoice has no opportunity');
    }

    @isTest
    static void testGetInvoicePDF_WithOpportunity() {
        Invoice__c inv = [SELECT Id FROM Invoice__c WHERE Opportunity__c != null LIMIT 1];
        Test.startTest();
        String result = DocGeneratorInvoice.getInvoicePDF(new List<Id>{ inv.Id });
        Test.stopTest();
        Assert.isNotNull(result, 'Result JSON should not be null');
        Assert.isTrue(result.contains('invoice'), 'Result should contain invoice data');
        Assert.isTrue(result.contains('opportunity'), 'Result should contain opportunity data');
        Assert.isTrue(result.contains('invoiceProducts'), 'Result should contain invoice products');
    }
}