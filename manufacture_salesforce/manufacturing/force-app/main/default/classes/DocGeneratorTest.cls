@isTest
private class DocGeneratorTest {

    @TestSetup
    static void setupData() {
        Account acc = new Account(Name = 'Test Account');
        insert acc;

        Opportunity opp = new Opportunity(
            Name        = 'Test Opp',
            AccountId   = acc.Id,
            StageName   = 'Prospecting',
            CloseDate   = Date.today().addDays(30)
        );
        insert opp;

        Quote q = new Quote(
            Name          = 'Test Quote',
            OpportunityId = opp.Id,
            Status        = 'Draft',
            Pricebook2Id  = Test.getStandardPricebookId(),
            BillingName   = 'Test Billing',
            ShippingName  = 'Test Shipping'
        );
        insert q;

        Product2 prod = new Product2(Name = 'Test Product', IsActive = true);
        insert prod;

        Id stdPricebookId = Test.getStandardPricebookId();

        PricebookEntry pbe = new PricebookEntry(
            Pricebook2Id = stdPricebookId,
            Product2Id   = prod.Id,
            UnitPrice    = 100.00,
            IsActive     = true
        );
        insert pbe;

        QuoteLineItem qli = new QuoteLineItem(
            QuoteId        = q.Id,
            Product2Id     = prod.Id,
            PricebookEntryId = pbe.Id,
            Quantity       = 2,
            UnitPrice      = 100.00
        );
        insert qli;
    }

    @isTest
    static void testGetQuotePDF() {
        Quote q = [SELECT Id FROM Quote LIMIT 1];
        Test.startTest();
        String result = DocGenerator.getQuotePDF(new List<Id>{ q.Id });
        Test.stopTest();
        Assert.isNotNull(result, 'Result JSON should not be null');
        Assert.isTrue(result.contains('quote'), 'Result should contain quote data');
        Assert.isTrue(result.contains('quoteProducts'), 'Result should contain quote line items');
    }
}