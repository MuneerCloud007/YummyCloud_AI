@IsTest
private class LeadCheckInControllerTest {
    // Bardhaman: lead address, a spot ~300 m away and one ~4 km away.
    private static final Decimal LEAD_LAT = 23.2324;
    private static final Decimal LEAD_LON = 87.8615;
    private static final Decimal NEAR_LAT = 23.2350;
    private static final Decimal NEAR_LON = 87.8630;
    private static final Decimal FAR_LAT = 23.2600;
    private static final Decimal FAR_LON = 87.8800;
    private static final String PLACE = 'GT Road, Rajbati, Bardhaman, Purba Bardhaman, West Bengal, 713104';

    /** Answers Nominatim (and any other callout a Lead flow makes) with a place name. */
    private class GeoMock implements HttpCalloutMock {
        private final Integer status;
        GeoMock(Integer status) {
            this.status = status;
        }
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(status);
            response.setHeader('Content-Type', 'application/json');
            response.setBody('{"display_name":"' + PLACE + ', India"}');
            return response;
        }
    }

    private static Lead newLead(String lastName, Boolean withLocation) {
        Lead lead = new Lead(
            LastName = lastName,
            Company = 'Check-In Test Co',
            Street = 'Peonpara',
            City = 'Bardhaman',
            State = 'West Bengal',
            PostalCode = '713103',
            Country = 'India'
        );
        if (withLocation) {
            lead.Latitude = LEAD_LAT;
            lead.Longitude = LEAD_LON;
        }
        insert lead;
        return lead;
    }

    /** Two salespeople with the feature's permission set (the new fields have no profile FLS). */
    @TestSetup
    static void createSalespeople() {
        Profile admin = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1];
        List<User> users = new List<User>();
        for (String alias : new List<String>{ 'lcsp', 'lcio' }) {
            users.add(
                new User(
                    Alias = alias,
                    Email = alias + '@leadcheckin.test',
                    Username = alias + '.' + System.currentTimeMillis() + '@leadcheckin.test',
                    LastName = 'Tester ' + alias,
                    ProfileId = admin.Id,
                    TimeZoneSidKey = 'Asia/Kolkata',
                    LocaleSidKey = 'en_IN',
                    EmailEncodingKey = 'UTF-8',
                    LanguageLocaleKey = 'en_US'
                )
            );
        }
        insert users;
        Id permissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'Akash_Lead_Check_In_User' LIMIT 1].Id;
        List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
        for (User user : users) {
            assignments.add(new PermissionSetAssignment(AssigneeId = user.Id, PermissionSetId = permissionSetId));
        }
        insert assignments;
    }

    private static User salesperson(String alias) {
        return [SELECT Id FROM User WHERE Alias = :alias AND Email = :(alias + '@leadcheckin.test') LIMIT 1];
    }

    private static User salesperson() {
        return salesperson('lcsp');
    }

    private static String openLeadOf(Id userId) {
        return [SELECT Open_Check_In_Lead__c FROM User WHERE Id = :userId].Open_Check_In_Lead__c;
    }

    private static String errorOf(Exception e) {
        return e.getMessage();
    }

    @IsTest
    static void checkInThenCheckOutCalculatesDistanceAndExpense() {
        System.runAs(salesperson()) {
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.rateOverride = 8;
            Lead lead = newLead('Visit', true);
            Datetime checkInGpsTime = Datetime.now().addMinutes(-5);
            Datetime checkOutGpsTime = Datetime.now().addMinutes(-2);

            Test.startTest();
            LeadCheckInController.CheckInResponse inResponse = LeadCheckInController.checkInWithCapturedAt(lead.Id, NEAR_LAT, NEAR_LON, 12, checkInGpsTime, 'Mobile GPS');
            Assert.areEqual('In Progress', inResponse.status);
            Assert.areEqual(0, inResponse.distanceKm);
            Assert.areEqual(8, inResponse.ratePerKm);
            Assert.isTrue(inResponse.distanceFromLeadM > 250 && inResponse.distanceFromLeadM < 400, 'from lead ' + inResponse.distanceFromLeadM);
            Assert.areEqual(String.valueOf(lead.Id), openLeadOf(UserInfo.getUserId()));
            Assert.areEqual('Check Out', [SELECT Check_In_Action__c FROM Lead WHERE Id = :lead.Id].Check_In_Action__c);

            LeadCheckInController.CheckInResponse outResponse = LeadCheckInController.checkOutCurrentVisitWithCapturedAt(FAR_LAT, FAR_LON, 20, checkOutGpsTime, 'Mobile GPS', 'Met the owner');
            Test.stopTest();

            Check_In__c saved = [
                SELECT Status__c, Distance_Travelled_Km__c, Travel_Expense__c, TravelNote__c, Open_Visit_Key__c, Check_In_Address__c, Check_Out_Address__c,
                    Device_Check_In_Location_Captured_At__c, Device_Check_Out_Location_Captured_At__c
                FROM Check_In__c
                WHERE Id = :outResponse.checkInId
            ];
            Decimal expectedKm = FieldSalesDistanceService.haversineKm(NEAR_LAT, NEAR_LON, FAR_LAT, FAR_LON).setScale(2, RoundingMode.HALF_UP);
            Assert.areEqual('Completed', saved.Status__c);
            Assert.areEqual(expectedKm, saved.Distance_Travelled_Km__c);
            Assert.areEqual((expectedKm * 8).setScale(2, RoundingMode.HALF_UP), saved.Travel_Expense__c);
            Assert.areEqual('Met the owner', saved.TravelNote__c);
            Assert.isNull(saved.Open_Visit_Key__c);
            Assert.areEqual(PLACE, saved.Check_In_Address__c, 'place name filled by the address job');
            Assert.areEqual(PLACE, saved.Check_Out_Address__c);
            Assert.areEqual(checkInGpsTime, saved.Device_Check_In_Location_Captured_At__c);
            Assert.areEqual(checkOutGpsTime, saved.Device_Check_Out_Location_Captured_At__c);
            Assert.isNull(openLeadOf(UserInfo.getUserId()));
            Assert.areEqual('Check In', [SELECT Check_In_Action__c FROM Lead WHERE Id = :lead.Id].Check_In_Action__c);

            LeadCheckInController.RecordVisitContext context = LeadCheckInController.getRecordVisitContext(lead.Id);
            Assert.areEqual(1, context.summary.visitsToday);
            Assert.areEqual(1, context.summary.visits.size());
            Assert.areEqual(expectedKm, context.summary.distanceKm);
            Assert.isNull(context.currentVisit);

            List<LeadCheckInController.CheckInRow> rows = LeadCheckInController.getMyCheckIns(lead.Id);
            Assert.areEqual(1, rows.size());
            Assert.areEqual(saved.Travel_Expense__c, rows[0].travelExpense);
        }
    }

    @IsTest
    static void rateComesFromCustomMetadata() {
        System.runAs(salesperson()) {
            Assert.areEqual(8, LeadCheckInController.getTravelRate(), 'Field_Sales_Expense_Config.Travel is ₹8/km');
            Assert.areEqual(27.36, LeadCheckInController.calculateTravelExpense(3.42, 8));
            Assert.areEqual(0, LeadCheckInController.calculateTravelExpense(null, 8));
        }
    }

    @IsTest
    static void cannotCheckInWhileVisitIsOpen() {
        System.runAs(salesperson()) {
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.rateOverride = 8;
            Lead first = newLead('First', true);
            Lead second = newLead('Second', true);
            LeadCheckInController.checkIn(first.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');

            try {
                LeadCheckInController.checkIn(second.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
                Assert.fail('Expected an open-visit error');
            } catch (AuraHandledException e) {
                Assert.isTrue(errorOf(e).contains('You are still checked in at'), errorOf(e));
            }
            Assert.areEqual('Busy', [SELECT Check_In_Action__c FROM Lead WHERE Id = :second.Id].Check_In_Action__c);

            LeadCheckInController.TravelState state = LeadCheckInController.getTravelState(second.Id);
            Assert.areEqual('Check Out', state.nextAction);
            Assert.areEqual(first.Id, state.openVisit.leadId);
        }
    }

    @IsTest
    static void duplicateOpenVisitIsBlockedByTheDatabase() {
        System.runAs(salesperson()) {
            LeadCheckInController.rateOverride = 8;
            Lead lead = newLead('Dup', true);
            insert new Check_In__c(Lead__c = lead.Id, Salesperson__c = UserInfo.getUserId(), Status__c = 'Completed', Open_Visit_Key__c = UserInfo.getUserId());
            // findOpenVisit sees no In Progress visit, so only the unique key stops the second open visit.
            try {
                LeadCheckInController.checkIn(lead.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
                Assert.fail('Expected a duplicate error');
            } catch (AuraHandledException e) {
                Assert.areEqual(LeadCheckInController.DUPLICATE_VISIT_ERROR, errorOf(e));
            }
        }
    }

    @IsTest
    static void checkInWorksWithCityOrStreetEvenWithoutCoordinates() {
        System.runAs(salesperson()) {
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.rateOverride = 8;

            Lead noAddress = new Lead(LastName = 'NoAddress', Company = 'Check-In Test Co');
            insert noAddress;
            try {
                LeadCheckInController.checkIn(noAddress.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
                Assert.fail('Expected a missing-address error');
            } catch (AuraHandledException e) {
                Assert.areEqual('The address is empty. Add the lead\'s City (or Street) before checking in.', errorOf(e));
            }

            // City + State that Salesforce could not geocode (e.g. Jahanpanah, Delhi): check-in still works.
            Lead notGeocoded = new Lead(LastName = 'NotGeocoded', Company = 'Check-In Test Co', City = 'Jahanpanah', State = 'Delhi');
            insert notGeocoded;
            LeadCheckInController.TravelState state = LeadCheckInController.getTravelState(notGeocoded.Id);
            Assert.isTrue(state.hasAddress);
            Assert.isFalse(state.hasLocation);
            Assert.areEqual('none', state.locationLevel);
            LeadCheckInController.CheckInResponse visit = LeadCheckInController.checkIn(notGeocoded.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
            Assert.areEqual('In Progress', visit.status);
            Assert.areEqual('none', visit.leadLocationLevel);
            Assert.isNull(visit.distanceFromLeadM);
            LeadCheckInController.CheckInResponse done = LeadCheckInController.checkOutCurrentVisit(FAR_LAT, FAR_LON, 10, 'Mobile GPS', null);
            Assert.isTrue(done.distanceKm > 0, 'distance travelled does not need the lead location');
            Assert.isTrue(done.expense > 0);

            // Street only is enough too.
            Lead streetOnly = new Lead(LastName = 'StreetOnly', Company = 'Check-In Test Co', Street = '12 MG Road');
            insert streetOnly;
            Assert.isNull(LeadCheckInController.getTravelState(streetOnly.Id).addressProblem);

            // PIN Code alone is not.
            Lead pinOnly = new Lead(LastName = 'PinOnly', Company = 'Check-In Test Co', PostalCode = '713101');
            insert pinOnly;
            Assert.areEqual(
                'This lead\'s address has only the PIN Code (713101). Add the City (or Street) before checking in.',
                LeadCheckInController.getTravelState(pinOnly.Id).addressProblem
            );
        }
    }

    @IsTest
    static void todaysActivityAddsUpEveryLeadVisitedToday() {
        System.runAs(salesperson()) {
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.rateOverride = 8;
            Lead lead1 = newLead('Route One', true);
            Lead lead2 = newLead('Route Two', true);

            // Lead 1: check in, check out.
            LeadCheckInController.checkIn(lead1.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
            LeadCheckInController.CheckInResponse visit1 = LeadCheckInController.checkOutCurrentVisit(FAR_LAT, FAR_LON, 10, 'Mobile GPS', null);
            // Lead 2: check in, check out (somewhere else).
            LeadCheckInController.checkIn(lead2.Id, LEAD_LAT, LEAD_LON, 10, 'Mobile GPS');
            LeadCheckInController.CheckInResponse visit2 = LeadCheckInController.checkOutCurrentVisit(NEAR_LAT, NEAR_LON, 10, 'Mobile GPS', null);

            // Total = sum of each visit's own Check In -> Check Out distance (travel between leads is not counted).
            Decimal km = (visit1.distanceKm + visit2.distanceKm).setScale(2, RoundingMode.HALF_UP);
            Decimal amount = (visit1.expense + visit2.expense).setScale(2, RoundingMode.HALF_UP);

            // The card shows the same day on every lead page.
            for (Id leadId : new List<Id>{ lead1.Id, lead2.Id }) {
                LeadCheckInController.VisitSummary day = LeadCheckInController.getRecordVisitContext(leadId).summary;
                Assert.areEqual(2, day.visitsToday);
                Assert.areEqual(km, day.distanceKm);
                Assert.areEqual(amount, day.expense);
                Assert.areEqual(2, day.visits.size());
                Assert.areEqual(lead1.Id, day.visits[0].leadId, 'in check-in order');
                Assert.areEqual(1, day.visits[0].sequence);
                Assert.areEqual(lead2.Id, day.visits[1].leadId);
                Assert.areEqual(visit2.distanceKm, day.visits[1].distanceKm);
                Assert.areEqual('Completed', day.visits[1].status);
            }
        }
    }

    @IsTest
    static void salespersonIsToldWhenTheAddressIsNotOnTheMap() {
        System.runAs(salesperson()) {
            LeadGeocodingService.activeOverride = true;
            Lead lead = new Lead(LastName = 'NotOnMap', Company = 'Check-In Test Co', City = 'Bardhamannn', State = 'West Bengal');
            insert lead;
            Assert.areEqual(
                'Locating this address on the map… This usually takes a few seconds.',
                LeadCheckInController.getTravelState(lead.Id).mapMessage
            );

            // The OpenStreetMap lookup found nothing.
            LeadGeocodeTriggerHandler.saving = true;
            update new Lead(Id = lead.Id, Geocode_Status__c = 'Not Found');
            LeadGeocodeTriggerHandler.saving = false;
            LeadCheckInController.TravelState state = LeadCheckInController.getTravelState(lead.Id);
            Assert.areEqual('Not Found', state.geocodeStatus);
            Assert.areEqual(
                'This lead\'s address (Bardhamannn, West Bengal) was not found on the map. Correct the spelling of the City and Street, save the lead, then check in.',
                state.mapMessage
            );
            Assert.areEqual(state.mapMessage, LeadCheckInController.getRecordVisitContext(lead.Id).mapMessage);

            // Check In is blocked until the spelling is corrected.
            try {
                LeadCheckInController.checkIn(lead.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
                Assert.fail('Expected a not-found error');
            } catch (AuraHandledException e) {
                Assert.areEqual(state.mapMessage, errorOf(e));
            }
            Assert.areEqual(0, [SELECT COUNT() FROM Check_In__c WHERE Lead__c = :lead.Id]);

            // A lead on the map, or one without a City / Street, has no map message.
            Assert.isNull(LeadCheckInController.getTravelState(newLead('OnMap', true).Id).mapMessage);
        }
    }

    @IsTest
    static void addressLevelDecidesCheckInAndDistance() {
        System.runAs(salesperson()) {
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.rateOverride = 8;

            // Only the country: asked for City, State and PIN Code.
            Lead countryOnly = new Lead(LastName = 'CountryOnly', Company = 'Check-In Test Co', Country = 'India');
            insert countryOnly;
            LeadCheckInController.TravelState countryState = LeadCheckInController.getTravelState(countryOnly.Id);
            Assert.isFalse(countryState.hasAddress);
            Assert.areEqual(
                'This lead\'s address has only the country (India). Add the City (or Street) before checking in.',
                countryState.addressProblem
            );
            try {
                LeadCheckInController.checkIn(countryOnly.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
                Assert.fail('Expected a country-only error');
            } catch (AuraHandledException e) {
                Assert.areEqual(countryState.addressProblem, errorOf(e));
            }

            // Only the state: Salesforce cannot place it, so the user is asked for City and PIN Code.
            Lead stateOnly = new Lead(LastName = 'StateOnly', Company = 'Check-In Test Co', State = 'West Bengal', Country = 'India');
            insert stateOnly;
            LeadCheckInController.TravelState onlyState = LeadCheckInController.getTravelState(stateOnly.Id);
            Assert.isFalse(onlyState.hasAddress);
            Assert.areEqual(
                'This lead\'s address has only the state (West Bengal). Add the City (or Street) before checking in.',
                onlyState.addressProblem
            );
            try {
                LeadCheckInController.checkIn(stateOnly.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
                Assert.fail('Expected a state-only error');
            } catch (AuraHandledException e) {
                Assert.areEqual(onlyState.addressProblem, errorOf(e));
            }

            // An address Salesforce could place only at state level: allowed, approximate, no distance to the lead.
            Lead stateLevel = new Lead(
                LastName = 'StateLevel',
                Company = 'Check-In Test Co',
                City = 'Unknown Village',
                State = 'West Bengal',
                Country = 'India',
                Latitude = 22.9868,
                Longitude = 87.855,
                GeocodeAccuracy = 'State'
            );
            insert stateLevel;
            LeadCheckInController.TravelState stateState = LeadCheckInController.getTravelState(stateLevel.Id);
            Assert.isTrue(stateState.hasAddress);
            Assert.areEqual('state', stateState.locationLevel);
            Assert.areEqual('West Bengal · state level', stateState.locationLabel);
            LeadCheckInController.CheckInResponse stateVisit = LeadCheckInController.checkIn(stateLevel.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
            Assert.isNull(stateVisit.distanceFromLeadM, 'no distance to the middle of a state');
            Assert.areEqual('state', stateVisit.leadLocationLevel);
            Assert.areEqual('State', [SELECT Lead_Geocode_Accuracy__c FROM Check_In__c WHERE Id = :stateVisit.checkInId].Lead_Geocode_Accuracy__c);
            LeadCheckInController.checkOutCurrentVisit(FAR_LAT, FAR_LON, 10, 'Mobile GPS', null);

            // City level: allowed and labelled with the city.
            Lead cityOnly = new Lead(
                LastName = 'CityOnly',
                Company = 'Check-In Test Co',
                City = 'Bardhaman',
                Latitude = LEAD_LAT,
                Longitude = LEAD_LON,
                GeocodeAccuracy = 'City'
            );
            insert cityOnly;
            LeadCheckInController.RecordVisitContext cityContext = LeadCheckInController.getRecordVisitContext(cityOnly.Id);
            Assert.areEqual('city', cityContext.locationLevel);
            Assert.areEqual('Bardhaman · city level', cityContext.locationLabel);

            // Full address (street level): exact, distance to the lead is stored.
            Lead full = newLead('Full', true);
            full.GeocodeAccuracy = 'Address';
            update full;
            LeadCheckInController.CheckInResponse fullVisit = LeadCheckInController.checkIn(full.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
            Assert.areEqual('exact', fullVisit.leadLocationLevel);
            Assert.isNotNull(fullVisit.distanceFromLeadM);
            Assert.isNull(LeadCheckInController.getTravelState(full.Id).locationLabel);
        }
    }

    @IsTest
    static void deviceLocationIsValidatedOnTheServer() {
        System.runAs(salesperson()) {
            LeadCheckInController.rateOverride = 8;
            Lead lead = newLead('Gps', true);
            Map<String, List<Object>> bad = new Map<String, List<Object>>{
                'out of range' => new List<Object>{ 95, LEAD_LON, 10, 'Mobile GPS' },
                'not recognised' => new List<Object>{ NEAR_LAT, NEAR_LON, 10, 'Carrier pigeon' },
                'did not report' => new List<Object>{ NEAR_LAT, NEAR_LON, null, 'Browser' },
                'not accurate enough' => new List<Object>{ NEAR_LAT, NEAR_LON, 150, 'Mobile GPS' }
            };
            for (String expected : bad.keySet()) {
                List<Object> args = bad.get(expected);
                try {
                    LeadCheckInController.checkIn(lead.Id, (Decimal) args[0], (Decimal) args[1], (Decimal) args[2], (String) args[3]);
                    Assert.fail('Expected rejection: ' + expected);
                } catch (AuraHandledException e) {
                    Assert.isTrue(errorOf(e).contains(expected) || errorOf(e).contains('missing or invalid'), expected + ' -> ' + errorOf(e));
                }
            }
            // A laptop reading of ±600 m is accepted (browser limit 1 km) and flagged low accuracy.
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.CheckInResponse response = LeadCheckInController.checkIn(lead.Id, NEAR_LAT, NEAR_LON, 600, 'Browser');
            Assert.isTrue([SELECT Low_Location_Accuracy__c FROM Check_In__c WHERE Id = :response.checkInId].Low_Location_Accuracy__c);
            // Check Out is never blocked by accuracy.
            LeadCheckInController.checkOutCurrentVisit(NEAR_LAT, NEAR_LON, 2500, 'Browser', null);
            Assert.areEqual('Completed', [SELECT Status__c FROM Check_In__c WHERE Id = :response.checkInId].Status__c);
        }
    }

    @IsTest
    static void checkOutWithoutOpenVisitFails() {
        System.runAs(salesperson()) {
            try {
                LeadCheckInController.checkOutCurrentVisit(NEAR_LAT, NEAR_LON, 10, 'Mobile GPS', null);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.areEqual('You have no open visit to check out of.', errorOf(e));
            }
        }
    }

    @IsTest
    static void eachUserSeesOnlyTheirOwnCheckInsAndState() {
        System.runAs(salesperson()) {
            Test.setMock(HttpCalloutMock.class, new GeoMock(200));
            LeadCheckInController.rateOverride = 8;
            Lead lead = newLead('Shared', true);
            User other = salesperson('lcio');

            System.runAs(other) {
                LeadCheckInController.checkIn(lead.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
            }
            // The other user's open visit does not block or change this user's state.
            Assert.isNull(openLeadOf(UserInfo.getUserId()));
            Assert.areEqual(0, LeadCheckInController.getMyCheckIns(lead.Id).size());
            LeadCheckInController.CheckInResponse mine = LeadCheckInController.checkIn(lead.Id, NEAR_LAT, NEAR_LON, 10, 'Mobile GPS');
            Assert.areEqual(1, LeadCheckInController.getMyCheckIns(lead.Id).size());
            Assert.areEqual(1, LeadCheckInController.getRecordVisitContext(lead.Id).summary.visitsToday);
            Assert.areEqual(mine.checkInId, LeadCheckInController.getRecordVisitContext(lead.Id).currentVisit.checkInId);
            Assert.areEqual(String.valueOf(lead.Id), openLeadOf(other.Id));
        }
    }

    @IsTest
    static void invalidRecordIdsAreRejected() {
        System.runAs(salesperson()) {
            try {
                LeadCheckInController.getTravelState(UserInfo.getUserId());
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.areEqual('Invalid lead record.', errorOf(e));
            }
            try {
                LeadCheckInController.getMyCheckIns(null);
                Assert.fail('Expected an error');
            } catch (AuraHandledException e) {
                Assert.areEqual('Invalid lead record.', errorOf(e));
            }
            Assert.isTrue(LeadCheckInController.hasCheckInAccess());
        }
    }

    @IsTest
    static void geocodingReturnsPlaceNameOrNull() {
        // startTest separates the callouts from the @TestSetup DML (otherwise "uncommitted work pending").
        Test.startTest();
        Test.setMock(HttpCalloutMock.class, new GeoMock(200));
        Assert.areEqual(PLACE, LeadCheckInController.getPlaceName(LEAD_LAT, LEAD_LON));
        Assert.isNull(FieldSalesGeocodingService.reverseGeocode(null, LEAD_LON));
        Test.setMock(HttpCalloutMock.class, new GeoMock(500));
        Assert.isNull(FieldSalesGeocodingService.reverseGeocode(LEAD_LAT, LEAD_LON));
        Test.stopTest();
    }
}