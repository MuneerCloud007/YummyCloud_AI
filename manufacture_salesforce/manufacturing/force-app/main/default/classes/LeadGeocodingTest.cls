@IsTest
private class LeadGeocodingTest {
    /**
     * Stands in for Nominatim: the free-text query (q) decides the answer.
     * "Nowhere" -> no match, "Atlantis" -> no match, "RateLimit" -> HTTP 429,
     * "Jahanpanah" -> suburb, anything else -> city.
     */
    private class NominatimMock implements HttpCalloutMock {
        public Integer calls = 0;
        public HttpResponse respond(HttpRequest request) {
            calls++;
            String q = EncodingUtil.urlDecode(request.getEndpoint().substringAfter('&q=').substringBefore('&'), 'UTF-8');
            Assert.areEqual('AkashManufacturing-LeadCheckIn/1.0 (Salesforce; cloudvandana.com)', request.getHeader('User-Agent'));
            if (q.contains('Throw')) {
                throw new CalloutException('You have uncommitted work pending. Please commit or rollback before calling out');
            }
            HttpResponse response = new HttpResponse();
            response.setHeader('Content-Type', 'application/json');
            if (q.contains('RateLimit')) {
                response.setStatusCode(429);
                response.setBody('{"error":"Too Many Requests"}');
            } else if (q.contains('Nowhere') || q.contains('Atlantis')) {
                response.setStatusCode(200);
                response.setBody('[]');
            } else if (q.contains('Jahanpanah')) {
                response.setStatusCode(200);
                response.setBody('[{"lat":"28.5276589","lon":"77.2398631","addresstype":"suburb"}]');
            } else {
                response.setStatusCode(200);
                response.setBody('[{"lat":"23.2385100","lon":"87.8625900","addresstype":"city"}]');
            }
            return response;
        }
    }

    private static Lead reload(Id leadId) {
        return [
            SELECT Latitude, Longitude, GeocodeAccuracy, Geocode_Source__c, Geocode_Status__c, Geocode_Message__c, Geocoded_At__c
            FROM Lead
            WHERE Id = :leadId
        ];
    }

    private static Lead geocodeNew(Lead lead) {
        LeadGeocodingService.activeOverride = true;
        Test.setMock(HttpCalloutMock.class, new NominatimMock());
        Test.startTest();
        insert lead;
        Assert.areEqual('Pending', reload(lead.Id).Geocode_Status__c);
        Test.stopTest();
        return reload(lead.Id);
    }

    @IsTest
    static void cityIsFoundAndStoredOnTheLead() {
        Lead saved = geocodeNew(new Lead(LastName = 'Geo City', Company = 'Geo Test', City = 'Bardhaman', State = 'West Bengal', Country = 'India'));
        Assert.areEqual('Found', saved.Geocode_Status__c);
        Assert.areEqual('OpenStreetMap', saved.Geocode_Source__c);
        Assert.areEqual(23.23851, saved.Latitude);
        Assert.areEqual(87.86259, saved.Longitude);
        Assert.areEqual('City', saved.GeocodeAccuracy);
        Assert.isNotNull(saved.Geocoded_At__c);
        Assert.isTrue(saved.Geocode_Message__c.contains('OpenStreetMap type: city'), saved.Geocode_Message__c);
    }

    @IsTest
    static void unknownStreetFallsBackToTheLocality() {
        Lead saved = geocodeNew(new Lead(LastName = 'Geo Street', Company = 'Geo Test', Street = '12 Nowhere Lane', City = 'Jahanpanah', State = 'Delhi'));
        Assert.areEqual('Found', saved.Geocode_Status__c);
        Assert.areEqual('Neighborhood', saved.GeocodeAccuracy, 'suburb level, found without the street');
        Assert.isTrue(saved.Geocode_Message__c.startsWith('Matched City, State ·'), saved.Geocode_Message__c);
    }

    @IsTest
    static void noMatchIsNotFound() {
        Lead saved = geocodeNew(new Lead(LastName = 'Geo None', Company = 'Geo Test', City = 'Atlantis', PostalCode = '000000'));
        Assert.areEqual('Not Found', saved.Geocode_Status__c);
        Assert.isNull(saved.Latitude);
        Assert.isTrue(saved.Geocode_Message__c.startsWith('No OpenStreetMap match'), saved.Geocode_Message__c);
    }

    @IsTest
    static void rateLimitIsRecordedAndStopsTheLookup() {
        Lead saved = geocodeNew(new Lead(LastName = 'Geo 429', Company = 'Geo Test', City = 'RateLimitCity'));
        Assert.areEqual('Error', saved.Geocode_Status__c);
        Assert.areEqual('HTTP 429 from OpenStreetMap (rate limited)', saved.Geocode_Message__c);
        Assert.isNull(saved.Latitude);
    }

    @IsTest
    static void failedCalloutIsRetriedThenError() {
        Lead saved = geocodeNew(new Lead(LastName = 'Geo Throw', Company = 'Geo Test', City = 'ThrowCity'));
        Assert.areEqual('Pending', saved.Geocode_Status__c, 'first failure: queued again');
        Assert.areEqual(1, LeadGeocodeBatch.attemptsSoFar(saved.Geocode_Message__c), saved.Geocode_Message__c);

        // Second failure: still Pending (attempt 2); third failure: Error.
        Test.setMock(HttpCalloutMock.class, new NominatimMock());
        LeadGeocodeBatch batch = new LeadGeocodeBatch();
        batch.execute(null, new List<Lead>{ new Lead(Id = saved.Id) });
        batch.saveResults();
        Lead second = [SELECT Geocode_Status__c, Geocode_Message__c FROM Lead WHERE Id = :saved.Id];
        Assert.areEqual('Pending', second.Geocode_Status__c);
        Assert.areEqual(2, LeadGeocodeBatch.attemptsSoFar(second.Geocode_Message__c), second.Geocode_Message__c);

        batch.execute(null, new List<Lead>{ new Lead(Id = saved.Id) });
        batch.saveResults();
        Lead failed = [SELECT Geocode_Status__c, Geocode_Message__c FROM Lead WHERE Id = :saved.Id];
        Assert.areEqual('Error', failed.Geocode_Status__c);
        Assert.isTrue(failed.Geocode_Message__c.startsWith('Lookup failed: You have uncommitted work'), failed.Geocode_Message__c);
        Assert.areEqual(0, LeadGeocodeBatch.attemptsSoFar('Matched City'), 'other messages are not retries');
    }

    @IsTest
    static void coordinatesEnteredWithTheLeadAreKept() {
        LeadGeocodingService.activeOverride = true;
        Lead lead = new Lead(LastName = 'Geo Manual', Company = 'Geo Test', City = 'Bardhaman', Latitude = 23.1, Longitude = 87.1);
        insert lead;
        Lead saved = reload(lead.Id);
        Assert.areEqual('Manual', saved.Geocode_Source__c);
        Assert.areEqual('Found', saved.Geocode_Status__c);
        Assert.areEqual(23.1, saved.Latitude);
    }

    @IsTest
    static void changingTheAddressClearsTheOldPointAndLooksUpAgain() {
        LeadGeocodingService.activeOverride = true;
        Lead lead = new Lead(LastName = 'Geo Move', Company = 'Geo Test', City = 'Bardhaman', Latitude = 23.1, Longitude = 87.1);
        insert lead;
        Test.setMock(HttpCalloutMock.class, new NominatimMock());
        Test.startTest();
        update new Lead(Id = lead.Id, City = 'Jahanpanah', State = 'Delhi');
        Lead pending = reload(lead.Id);
        Assert.areEqual('Pending', pending.Geocode_Status__c);
        Assert.isNull(pending.Latitude, 'the old point belongs to the old address');
        Test.stopTest();
        Lead saved = reload(lead.Id);
        Assert.areEqual(28.527659, saved.Latitude);
        Assert.areEqual('Neighborhood', saved.GeocodeAccuracy);

        // Saving other fields does not trigger a new lookup.
        update new Lead(Id = lead.Id, Company = 'Geo Test 2');
        Assert.areEqual('Found', reload(lead.Id).Geocode_Status__c);

        // Neither does changing only spaces or upper / lower case.
        update new Lead(Id = lead.Id, City = '  JAHANPANAH ', State = 'delhi');
        Lead same = reload(lead.Id);
        Assert.areEqual('Found', same.Geocode_Status__c, 'case / space only: not a new address');
        Assert.areEqual(28.527659, same.Latitude, 'point kept');
    }

    @IsTest
    static void addressComparisonIgnoresCaseAndSpaces() {
        Lead before = new Lead(Street = '12  MG Road', City = 'Bardhaman', State = 'West Bengal');
        Assert.isFalse(LeadGeocodeTriggerHandler.addressChanged(new Lead(Street = '12 mg road ', City = 'BARDHAMAN', State = 'west  bengal'), before));
        Assert.isTrue(LeadGeocodeTriggerHandler.addressChanged(new Lead(Street = '12 MG Road', City = 'Bardhamannn', State = 'West Bengal'), before));
        Assert.isTrue(LeadGeocodeTriggerHandler.addressChanged(new Lead(Street = '12 MG Road', City = 'Bardhaman', State = 'West Bengal', PostalCode = '713101'), before));
    }

    @IsTest
    static void stateOrCountryOnlyIsNotLookedUp() {
        LeadGeocodingService.activeOverride = true;
        Lead lead = new Lead(LastName = 'Geo State', Company = 'Geo Test', State = 'West Bengal', Country = 'India');
        insert lead;
        Lead saved = reload(lead.Id);
        Assert.isNull(saved.Geocode_Status__c);
        Assert.areEqual('Add a City or Street to place this lead on the map.', saved.Geocode_Message__c);
    }

    @IsTest
    static void switchedOffMeansNoLookup() {
        LeadGeocodingService.activeOverride = false;
        Lead lead = new Lead(LastName = 'Geo Off', Company = 'Geo Test', City = 'Bardhaman');
        insert lead;
        Assert.isNull(reload(lead.Id).Geocode_Status__c);
    }

    @IsTest
    static void backfillQueuesExistingLeadsWithoutCoordinates() {
        LeadGeocodingService.activeOverride = false;
        Lead lead = new Lead(LastName = 'Geo Old', Company = 'Geo Test', City = 'Bardhaman');
        insert lead;
        LeadGeocodingService.activeOverride = true;
        Test.setMock(HttpCalloutMock.class, new NominatimMock());
        Test.startTest();
        Assert.areEqual(1, LeadGeocodeBatch.backfill());
        Test.stopTest();
        Assert.areEqual('Found', reload(lead.Id).Geocode_Status__c);
    }

    @IsTest
    static void queriesAndAccuracyMapping() {
        List<List<String>> queries = LeadGeocodingService.buildQueries(
            new Lead(Street = '12 MG Road', City = 'Bardhaman', State = 'West Bengal', PostalCode = '713101', Country = 'India')
        );
        Assert.areEqual(3, queries.size());
        Assert.areEqual('12 MG Road, Bardhaman, West Bengal, 713101, India', String.join(queries[0], ', '));
        Assert.areEqual('Bardhaman, West Bengal, 713101, India', String.join(queries[1], ', '));
        Assert.areEqual('Bardhaman, West Bengal, India', String.join(queries[2], ', '));
        Assert.areEqual(1, LeadGeocodingService.buildQueries(new Lead(Street = '12 MG Road')).size());

        Assert.areEqual('Address', LeadGeocodingService.accuracyFor('building', true));
        Assert.areEqual('Neighborhood', LeadGeocodingService.accuracyFor('amenity', false));
        Assert.areEqual('Neighborhood', LeadGeocodingService.accuracyFor('railway', false), 'e.g. Saket metro station for "Saket"');
        Assert.areEqual('Street', LeadGeocodingService.accuracyFor('road', true));
        Assert.areEqual('Zip', LeadGeocodingService.accuracyFor('postcode', false));
        Assert.areEqual('Neighborhood', LeadGeocodingService.accuracyFor('suburb', false));
        Assert.areEqual('City', LeadGeocodingService.accuracyFor('town', false));
        Assert.areEqual('County', LeadGeocodingService.accuracyFor('state_district', false));
        Assert.areEqual('State', LeadGeocodingService.accuracyFor('state', false));
        Assert.areEqual('Unknown', LeadGeocodingService.accuracyFor('country', false));
        Assert.isTrue(LeadGeocodingService.MIN_INTERVAL_MS >= 1000, 'Nominatim allows at most 1 request per second');
    }
}