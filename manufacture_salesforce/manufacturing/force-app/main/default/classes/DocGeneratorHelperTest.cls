@isTest
private class DocGeneratorHelperTest {

    private class SuccessMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setBody('{"base64Data":"dGVzdFBERkRhdGE=","fileName":"test_document.pdf"}');
            res.setStatusCode(200);
            return res;
        }
    }

    private class ErrorMock implements HttpCalloutMock {
        public HTTPResponse respond(HTTPRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(500);
            res.setBody('Internal Server Error');
            return res;
        }
    }

    @isTest
    static void testGeneratePDF_BlankBody() {
        List<String> result = DocGeneratorHelper.generatePDF('', '/quote/generate');
        Assert.isNull(result, 'Should return null for blank request body');
    }

    @isTest
    static void testGeneratePDF_BlankEndpoint() {
        List<String> result = DocGeneratorHelper.generatePDF('{"key":"value"}', '');
        Assert.isNull(result, 'Should return null for blank endpoint');
    }

    @isTest
    static void testGeneratePDF_Success() {
        Test.setMock(HttpCalloutMock.class, new SuccessMock());
        Test.startTest();
        List<String> result = DocGeneratorHelper.generatePDF('{"key":"value"}', '/quote/generate');
        Test.stopTest();
        Assert.isNotNull(result, 'Result should not be null on 200 response');
        Assert.areEqual('dGVzdFBERkRhdGE=', result[0], 'Should return base64 data from response');
    }

    @isTest
    static void testGeneratePDF_Error() {
        Test.setMock(HttpCalloutMock.class, new ErrorMock());
        Test.startTest();
        List<String> result = DocGeneratorHelper.generatePDF('{"key":"value"}', '/quote/generate');
        Test.stopTest();
        Assert.isNotNull(result, 'Result should not be null on error response');
        Assert.isTrue(result[0].contains('Error'), 'Should return error message on non-200 response');
    }
}