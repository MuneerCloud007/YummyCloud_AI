@IsTest
private class AccountGeocodeTest {
    /** Stands in for Nominatim: "Nowhere" -> no match, "RateLimit" -> HTTP 429, "Austin" -> only found worldwide, anything else -> a city. */
    private class NominatimMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            String q = EncodingUtil.urlDecode(request.getEndpoint().substringAfter('&q=').substringBefore('&'), 'UTF-8');
            HttpResponse response = new HttpResponse();
            response.setHeader('Content-Type', 'application/json');
            if (q.contains('RateLimit')) {
                response.setStatusCode(429);
                response.setBody('{"error":"Too Many Requests"}');
            } else if (q.contains('Nowhere') || (q.contains('Austin') && request.getEndpoint().contains('countrycodes=in'))) {
                response.setStatusCode(200);
                response.setBody('[]');
            } else {
                response.setStatusCode(200);
                response.setBody('[{"lat":"22.5726000","lon":"88.3639000","addresstype":"city"}]');
            }
            return response;
        }
    }

    private static Account reload(Id accountId) {
        return [
            SELECT BillingLatitude, BillingLongitude, BillingGeocodeAccuracy, Billing_Geocode_Status__c, Billing_Geocode_Message__c
            FROM Account
            WHERE Id = :accountId
            WITH SYSTEM_MODE
        ];
    }

    private static Account geocodeNew(Account acc) {
        LeadGeocodingService.activeOverride = true;
        Test.setMock(HttpCalloutMock.class, new NominatimMock());
        Test.startTest();
        insert acc;
        Assert.areEqual('Pending', reload(acc.Id).Billing_Geocode_Status__c);
        Test.stopTest();
        return reload(acc.Id);
    }

    @IsTest
    static void billingAddressIsFoundAndStored() {
        Account saved = geocodeNew(new Account(Name = 'Geo Kolkata', BillingCity = 'Kolkata', BillingState = 'West Bengal', BillingCountry = 'India'));
        Assert.areEqual('Found', saved.Billing_Geocode_Status__c);
        Assert.areEqual(22.5726, saved.BillingLatitude);
        Assert.areEqual(88.3639, saved.BillingLongitude);
        Assert.areEqual('City', saved.BillingGeocodeAccuracy);
    }

    @IsTest
    static void addressWithoutCountryIsSearchedWorldwideWhenNotInIndia() {
        Account saved = geocodeNew(new Account(Name = 'Geo Austin', BillingStreet = '312 Constitution Place', BillingCity = 'Austin', BillingState = 'TX'));
        Assert.areEqual('Found', saved.Billing_Geocode_Status__c);
        Assert.isNotNull(saved.BillingLatitude);
        Assert.isTrue(saved.Billing_Geocode_Message__c.contains('(worldwide)'), saved.Billing_Geocode_Message__c);
    }

    @IsTest
    static void unknownAddressIsNotFound() {
        Account saved = geocodeNew(new Account(Name = 'Geo Nowhere', BillingCity = 'Nowhere'));
        Assert.areEqual('Not Found', saved.Billing_Geocode_Status__c);
        Assert.isNull(saved.BillingLatitude);
    }

    @IsTest
    static void rateLimitIsAnError() {
        Account saved = geocodeNew(new Account(Name = 'Geo Limit', BillingCity = 'RateLimit'));
        Assert.areEqual('Error', saved.Billing_Geocode_Status__c);
        Assert.isTrue(saved.Billing_Geocode_Message__c.contains('429'), saved.Billing_Geocode_Message__c);
    }

    @IsTest
    static void coordinatesEnteredWithTheAddressAreKept() {
        LeadGeocodingService.activeOverride = true;
        Account acc = new Account(Name = 'Geo Manual', BillingCity = 'Pune', BillingLatitude = 18.52, BillingLongitude = 73.85);
        insert acc;
        Account saved = reload(acc.Id);
        Assert.areEqual('Found', saved.Billing_Geocode_Status__c);
        Assert.areEqual(18.52, saved.BillingLatitude);
    }

    @IsTest
    static void changedBillingAddressClearsOldPointAndShippingIsIgnored() {
        LeadGeocodingService.activeOverride = true;
        Account acc = new Account(Name = 'Geo Move', BillingCity = 'Pune', BillingLatitude = 18.52, BillingLongitude = 73.85);
        insert acc;

        // A shipping change does not touch the billing point.
        update new Account(Id = acc.Id, ShippingCity = 'Mumbai');
        Assert.areEqual(18.52, reload(acc.Id).BillingLatitude);

        // Only spaces / case changed: not a new address.
        update new Account(Id = acc.Id, BillingCity = '  PUNE ');
        Assert.areEqual(18.52, reload(acc.Id).BillingLatitude);

        update new Account(Id = acc.Id, BillingCity = 'Nagpur');
        Account saved = reload(acc.Id);
        Assert.isNull(saved.BillingLatitude);
        Assert.areEqual('Pending', saved.Billing_Geocode_Status__c);
    }

    @IsTest
    static void accountWithoutUsableAddressIsNotLookedUp() {
        LeadGeocodingService.activeOverride = true;
        Account acc = new Account(Name = 'Geo Country Only', BillingCountry = 'India');
        insert acc;
        Assert.isNull(reload(acc.Id).Billing_Geocode_Status__c);
    }

    @IsTest
    static void backfillQueuesExistingAccounts() {
        LeadGeocodingService.activeOverride = false;
        Account acc = new Account(Name = 'Geo Old', BillingCity = 'Kolkata');
        insert acc;
        Assert.isNull(reload(acc.Id).Billing_Geocode_Status__c);

        LeadGeocodingService.activeOverride = true;
        Test.setMock(HttpCalloutMock.class, new NominatimMock());
        Test.startTest();
        Assert.areEqual(1, AccountGeocodeBatch.backfill());
        Test.stopTest();
        Assert.areEqual('Found', reload(acc.Id).Billing_Geocode_Status__c);
    }

    @IsTest
    static void retryMessageCountsAttempts() {
        Assert.areEqual(0, AccountGeocodeBatch.attemptsSoFar(null));
        Assert.areEqual(2, AccountGeocodeBatch.attemptsSoFar('Lookup failed (attempt 2 of 3); retrying in a minute.'));
    }
}