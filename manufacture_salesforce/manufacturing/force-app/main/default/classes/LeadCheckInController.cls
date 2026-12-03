/**
 * Backend for lead check-ins: the Lead page header actions (Check In / Check Out),
 * the Lead side card (leadRecordVisit) and the Check-Ins tab (leadMyCheckIns).
 *
 * A visit is one Check_In__c: Check In stores the device GPS where the
 * salesperson is, Check Out stores the device GPS on leaving. Distance is
 * check-in GPS -> check-out GPS (Haversine) and the travel expense is
 * distance x the rate in Field_Sales_Expense_Config__mdt (Travel), both set at
 * Check Out. The lead's location is its standard Address, geocoded by
 * Salesforce (Latitude / Longitude); this class never writes to the Lead.
 *
 * The salesperson is always UserInfo.getUserId() and the date is always
 * Date.today(); distance, rate and amount are computed here and never accepted
 * from the client.
 */
public with sharing class LeadCheckInController {
    public static final String STATUS_IN_PROGRESS = 'In Progress';
    public static final String STATUS_COMPLETED = 'Completed';
    public static final String STATUS_CANCELLED = 'Cancelled';

    public static final String ACTION_CHECK_IN = 'Check In';
    public static final String ACTION_CHECK_OUT = 'Check Out';

    /** Phone GPS limit for Check In. */
    public static final Decimal MAX_ACCURACY_M = 100;
    /** Laptops without GPS rarely do better than a few hundred metres; such visits are flagged Low Accuracy. */
    public static final Decimal MAX_BROWSER_ACCURACY_M = 1000;
    public static final String SOURCE_MOBILE = 'Mobile GPS';
    public static final String SOURCE_BROWSER = 'Browser';

    private static final Integer MAX_ROWS = 200;
    private static final String GENERIC_ERROR = 'Something went wrong. Please try again or contact your administrator.';
    @TestVisible
    private static final String DUPLICATE_VISIT_ERROR = 'This visit was already saved (double tap or another open tab). Refresh the page to see it.';
    @TestVisible
    private static final String NO_ACCESS_ERROR = 'You do not have access to lead check-ins. Ask your administrator to assign the "Akash Lead Check-In User" permission set.';
    @TestVisible
    private static final String NO_RATE_ERROR = 'Travel reimbursement rate is not configured. Please contact your administrator.';

    /** Test hook: replaces the custom metadata rate. */
    @TestVisible
    private static Decimal rateOverride;

    // ---------------------------------------------------------------- DTOs

    public class TravelState {
        /** Check In when the user has no open visit, else Check Out (of the open visit, wherever it is). */
        @AuraEnabled
        public String nextAction;
        @AuraEnabled
        public Id leadId;
        @AuraEnabled
        public String leadName;
        @AuraEnabled
        public Boolean hasAddress;
        @AuraEnabled
        public Boolean hasLocation;
        @AuraEnabled
        public Boolean isConverted;
        /** Why the address is not usable for check-in (only a country, or empty); null when it is. */
        @AuraEnabled
        public String addressProblem;
        /** exact, pin, area, city or state: how precise Salesforce's map point for the lead is. */
        @AuraEnabled
        public String locationLevel;
        /** e.g. "West Bengal · state level"; null when exact. */
        @AuraEnabled
        public String locationLabel;
        /** OpenStreetMap lookup of the lead address: Pending, Found, Not Found, Error (blank when never looked up). */
        @AuraEnabled
        public String geocodeStatus;
        /** Message for the salesperson when the lead is not on the map (not found, still looking, lookup failed); null when it is. */
        @AuraEnabled
        public String mapMessage;
        @AuraEnabled
        public Decimal leadLatitude;
        @AuraEnabled
        public Decimal leadLongitude;
        /** Set only when nextAction is Check Out. */
        @AuraEnabled
        public CheckInResponse openVisit;
    }

    public class RecordVisitContext {
        @AuraEnabled
        public Id leadId;
        @AuraEnabled
        public String leadName;
        @AuraEnabled
        public Boolean hasAddress;
        @AuraEnabled
        public Boolean hasLocation;
        @AuraEnabled
        public Boolean isConverted;
        @AuraEnabled
        public String addressProblem;
        @AuraEnabled
        public String locationLevel;
        @AuraEnabled
        public String locationLabel;
        /** OpenStreetMap lookup of the lead address: Pending, Found, Not Found, Error (blank when never looked up). */
        @AuraEnabled
        public String geocodeStatus;
        /** Message for the salesperson when the lead is not on the map (not found, still looking, lookup failed); null when it is. */
        @AuraEnabled
        public String mapMessage;
        /** The user's open visit (any lead), if there is one. */
        @AuraEnabled
        public CheckInResponse currentVisit;
        @AuraEnabled
        public VisitSummary summary;
    }

    /**
     * The current user's day across ALL leads: the same on every lead page. Distance is the
     * sum of each visit's own Check In -> Check Out distance; travel between leads is not counted.
     */
    public class VisitSummary {
        @AuraEnabled
        public Integer visitsToday = 0;
        @AuraEnabled
        public Decimal distanceKm = 0;
        @AuraEnabled
        public Decimal expense = 0;
        /** Today's visits in check-in order. */
        @AuraEnabled
        public List<DayVisit> visits = new List<DayVisit>();
    }

    public class DayVisit {
        @AuraEnabled
        public Integer sequence;
        @AuraEnabled
        public Id checkInId;
        @AuraEnabled
        public String checkInName;
        @AuraEnabled
        public Id leadId;
        @AuraEnabled
        public String leadName;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public Datetime checkInTime;
        @AuraEnabled
        public Datetime checkOutTime;
        @AuraEnabled
        public Decimal distanceKm;
        @AuraEnabled
        public Decimal expense;
    }

    public class CheckInResponse {
        @AuraEnabled
        public Id checkInId;
        @AuraEnabled
        public String checkInName;
        @AuraEnabled
        public Id leadId;
        @AuraEnabled
        public String leadName;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public Datetime checkInTime;
        @AuraEnabled
        public Datetime checkOutTime;
        @AuraEnabled
        public Decimal checkInLatitude;
        @AuraEnabled
        public Decimal checkInLongitude;
        @AuraEnabled
        public String checkInAddress;
        @AuraEnabled
        public Decimal checkOutLatitude;
        @AuraEnabled
        public Decimal checkOutLongitude;
        @AuraEnabled
        public String checkOutAddress;
        @AuraEnabled
        public Decimal leadLatitude;
        @AuraEnabled
        public Decimal leadLongitude;
        /** Null when the lead's location is approximate (city / state level). */
        @AuraEnabled
        public Decimal distanceFromLeadM;
        @AuraEnabled
        public String leadLocationLevel;
        @AuraEnabled
        public Decimal distanceKm = 0;
        @AuraEnabled
        public Decimal ratePerKm;
        @AuraEnabled
        public Decimal expense = 0;
    }

    public class CheckInRow {
        @AuraEnabled
        public Id id;
        @AuraEnabled
        public String name;
        @AuraEnabled
        public String status;
        @AuraEnabled
        public Datetime checkInTime;
        @AuraEnabled
        public Datetime checkOutTime;
        @AuraEnabled
        public String checkOutAddress;
        @AuraEnabled
        public Decimal checkOutLatitude;
        @AuraEnabled
        public Decimal checkOutLongitude;
        @AuraEnabled
        public Decimal distanceKm;
        @AuraEnabled
        public Decimal travelExpense;
    }

    // ---------------------------------------------------------------- API

    /**
     * Which action the user should take next, worked out from their Check In
     * records (the source of truth). Also re-syncs User.Open_Check_In_Lead__c so
     * the Lead page header shows the matching button.
     */
    @AuraEnabled
    public static TravelState getTravelState(Id leadId) {
        try {
            Lead lead = getLead(leadId);
            TravelState state = new TravelState();
            state.leadId = lead.Id;
            state.leadName = lead.Name;
            state.addressProblem = addressProblem(lead);
            state.hasAddress = state.addressProblem == null;
            state.hasLocation = FieldSalesDistanceService.isValidCoordinate(lead.Latitude, lead.Longitude);
            state.isConverted = lead.IsConverted;
            state.locationLevel = leadLevel(lead);
            state.locationLabel = locationLabel(lead, state.locationLevel);
            state.geocodeStatus = lead.Geocode_Status__c;
            state.mapMessage = mapMessage(lead);
            state.leadLatitude = lead.Latitude;
            state.leadLongitude = lead.Longitude;

            Check_In__c open = findOpenVisit(UserInfo.getUserId());
            if (open != null) {
                state.nextAction = ACTION_CHECK_OUT;
                state.openVisit = buildResponse(open);
            } else {
                state.nextAction = ACTION_CHECK_IN;
            }
            syncOpenVisit(UserInfo.getUserId(), open == null ? null : open.Lead__c, open == null ? null : open.Account__c);
            return state;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    /** Lead side card: the user's open visit and their activity at this lead. */
    @AuraEnabled
    public static RecordVisitContext getRecordVisitContext(Id leadId) {
        try {
            Lead lead = getLead(leadId);
            Id userId = UserInfo.getUserId();
            RecordVisitContext context = new RecordVisitContext();
            context.leadId = lead.Id;
            context.leadName = lead.Name;
            context.addressProblem = addressProblem(lead);
            context.hasAddress = context.addressProblem == null;
            context.hasLocation = FieldSalesDistanceService.isValidCoordinate(lead.Latitude, lead.Longitude);
            context.isConverted = lead.IsConverted;
            context.locationLevel = leadLevel(lead);
            context.locationLabel = locationLabel(lead, context.locationLevel);
            context.geocodeStatus = lead.Geocode_Status__c;
            context.mapMessage = mapMessage(lead);
            context.summary = getDaySummary(userId, Date.today());
            Check_In__c open = findOpenVisit(userId);
            if (open != null) {
                context.currentVisit = buildResponse(open);
            }
            return context;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    /** Check-Ins tab: the current user's own check-ins at this lead, newest first. */
    @AuraEnabled
    public static List<CheckInRow> getMyCheckIns(Id leadId) {
        try {
            validateLeadId(leadId);
            Id userId = UserInfo.getUserId();
            List<CheckInRow> rows = new List<CheckInRow>();
            for (Check_In__c visit : [
                SELECT
                    Id,
                    Name,
                    Status__c,
                    Check_In_Time__c,
                    Check_Out_Time__c,
                    Check_Out_Address__c,
                    Device_Check_Out_Latitude__c,
                    Device_Check_Out_Longitude__c,
                    Distance_Travelled_Km__c,
                    Travel_Expense__c
                FROM Check_In__c
                WHERE Lead__c = :leadId AND Salesperson__c = :userId
                WITH USER_MODE
                ORDER BY Check_In_Time__c DESC, Name DESC
                LIMIT :MAX_ROWS
            ]) {
                CheckInRow row = new CheckInRow();
                row.id = visit.Id;
                row.name = visit.Name;
                row.status = visit.Status__c;
                row.checkInTime = visit.Check_In_Time__c;
                row.checkOutTime = visit.Check_Out_Time__c;
                row.checkOutAddress = visit.Check_Out_Address__c;
                row.checkOutLatitude = visit.Device_Check_Out_Latitude__c;
                row.checkOutLongitude = visit.Device_Check_Out_Longitude__c;
                row.distanceKm = visit.Distance_Travelled_Km__c;
                row.travelExpense = visit.Travel_Expense__c;
                rows.add(row);
            }
            return rows;
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    /** Place name for a device location, shown in the pop-up right after capture. Null if the lookup fails. */
    @AuraEnabled
    public static String getPlaceName(Decimal latitude, Decimal longitude) {
        return FieldSalesGeocodingService.reverseGeocode(latitude, longitude);
    }

    @AuraEnabled
    public static CheckInResponse checkIn(Id leadId, Decimal deviceLatitude, Decimal deviceLongitude, Decimal deviceAccuracy, String locationSource) {
        return checkInWithCapturedAt(leadId, deviceLatitude, deviceLongitude, deviceAccuracy, Datetime.now(), locationSource);
    }

    /** Cache-aware entry point. The action time and the GPS measurement time are intentionally stored separately. */
    @AuraEnabled
    public static CheckInResponse checkInWithCapturedAt(
        Id leadId,
        Decimal deviceLatitude,
        Decimal deviceLongitude,
        Decimal deviceAccuracy,
        Datetime locationCapturedAt,
        String locationSource
    ) {
        try {
            DeviceFix fix = new DeviceFix(deviceLatitude, deviceLongitude, deviceAccuracy, locationSource, locationCapturedAt);
            return doCheckIn(leadId, fix);
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    /** Checks out of the user's open visit, whichever lead page it is called from. */
    @AuraEnabled
    public static CheckInResponse checkOutCurrentVisit(
        Decimal deviceLatitude,
        Decimal deviceLongitude,
        Decimal deviceAccuracy,
        String locationSource,
        String notes
    ) {
        return checkOutCurrentVisitWithCapturedAt(
            deviceLatitude,
            deviceLongitude,
            deviceAccuracy,
            Datetime.now(),
            locationSource,
            notes
        );
    }

    /** Cache-aware Check Out counterpart. */
    @AuraEnabled
    public static CheckInResponse checkOutCurrentVisitWithCapturedAt(
        Decimal deviceLatitude,
        Decimal deviceLongitude,
        Decimal deviceAccuracy,
        Datetime locationCapturedAt,
        String locationSource,
        String notes
    ) {
        try {
            // Check Out is never blocked by poor accuracy; worse than +-100 m is flagged Low Location Accuracy.
            DeviceFix fix = new DeviceFix(deviceLatitude, deviceLongitude, deviceAccuracy, locationSource, null, locationCapturedAt);
            Check_In__c open = findOpenVisit(UserInfo.getUserId());
            if (open == null) {
                throw new FieldSalesException('You have no open visit to check out of.');
            }
            if (open.Lead__c == null) {
                throw new FieldSalesException('You are checked in at an Account. Open that Account and check out there.');
            }
            return doCheckOut(open, fix, notes);
        } catch (Exception e) {
            throw toAuraException(e);
        }
    }

    // ---------------------------------------------------------------- Device location

    /**
     * A device location validated on the server: coordinates in range, a known
     * source, and an accuracy within the limit for that source. The phone app may
     * not report accuracy; a browser always does, so it is required there.
     */
    public class DeviceFix {
        public Decimal latitude;
        public Decimal longitude;
        public Decimal accuracy;
        public String source;
        public Datetime capturedAt;

        public DeviceFix(Decimal latitude, Decimal longitude, Decimal accuracy, String source) {
            this(latitude, longitude, accuracy, source, source == SOURCE_BROWSER ? MAX_BROWSER_ACCURACY_M : MAX_ACCURACY_M, Datetime.now());
        }

        public DeviceFix(Decimal latitude, Decimal longitude, Decimal accuracy, String source, Datetime capturedAt) {
            this(latitude, longitude, accuracy, source, source == SOURCE_BROWSER ? MAX_BROWSER_ACCURACY_M : MAX_ACCURACY_M, capturedAt);
        }

        public DeviceFix(Decimal latitude, Decimal longitude, Decimal accuracy, String source, Decimal maxAccuracy) {
            this(latitude, longitude, accuracy, source, maxAccuracy, Datetime.now());
        }

        public DeviceFix(
            Decimal latitude,
            Decimal longitude,
            Decimal accuracy,
            String source,
            Decimal maxAccuracy,
            Datetime capturedAt
        ) {
            FieldSalesDistanceService.validateCoordinates(latitude, longitude, 'Your device');
            if (source != SOURCE_MOBILE && source != SOURCE_BROWSER) {
                throw new FieldSalesException('Your device location source is not recognised. Please refresh and try again.');
            }
            if (accuracy == null && source == SOURCE_BROWSER) {
                throw new FieldSalesException('Your device did not report location accuracy. Please try again.');
            }
            if (accuracy != null && accuracy < 0) {
                throw new FieldSalesException('Your device location accuracy is invalid. Please try again.');
            }
            // maxAccuracy null = no limit (Check Out); the reading is still saved and flagged if poor.
            if (accuracy != null && maxAccuracy != null && accuracy > maxAccuracy) {
                throw new FieldSalesException(
                    'Your location is not accurate enough (±' +
                        accuracy.setScale(0, RoundingMode.HALF_UP) +
                        ' m). It must be within ±' +
                        maxAccuracy +
                        ' m. Move to an open area and try again.'
                );
            }
            this.latitude = latitude;
            this.longitude = longitude;
            this.accuracy = accuracy == null ? null : accuracy.setScale(1, RoundingMode.HALF_UP);
            this.source = source;
            this.capturedAt = capturedAt == null ? Datetime.now() : capturedAt;
        }
    }

    // ---------------------------------------------------------------- Check in / out

    private static CheckInResponse doCheckIn(Id leadId, DeviceFix fix) {
        Lead lead = getLead(leadId);
        if (lead.IsConverted) {
            throw new FieldSalesException('This lead is converted. Check-ins can\'t be added.');
        }
        String problem = addressProblem(lead);
        if (problem != null) {
            throw new FieldSalesException(problem);
        }
        // An address the map lookup could not find is usually misspelt: the salesperson must correct it first.
        if (isAddressNotFound(lead)) {
            throw new FieldSalesException(mapMessage(lead));
        }
        // An address still being located (or not yet looked up) is fine: the visit's own GPS, distance and expense do not need it.

        Id userId = UserInfo.getUserId();
        Check_In__c open = findOpenVisit(userId);
        if (open != null) {
            String since = open.Check_In_Date__c == Date.today() ? '' : ' since ' + open.Check_In_Date__c.format();
            throw new FieldSalesException(
                'You are still checked in at ' + visitName(open) + since + '. Check out there before starting a new visit.'
            );
        }

        // Distance to the lead is only meaningful when Salesforce placed the lead at street / address level.
        Boolean located = FieldSalesDistanceService.isValidCoordinate(lead.Latitude, lead.Longitude);
        Boolean exact = leadLevel(lead) == LEVEL_EXACT;
        Decimal fromLeadKm = exact ? FieldSalesDistanceService.haversineKm(fix.latitude, fix.longitude, lead.Latitude, lead.Longitude) : null;
        Check_In__c visit = new Check_In__c(
            Lead__c = lead.Id,
            Salesperson__c = userId,
            Check_In_Date__c = Date.today(),
            Check_In_Time__c = Datetime.now(),
            Status__c = STATUS_IN_PROGRESS,
            Device_Check_In_Latitude__c = fix.latitude,
            Device_Check_In_Longitude__c = fix.longitude,
            Check_In_Accuracy_M__c = fix.accuracy,
            Check_In_Location_Source__c = fix.source,
            Device_Check_In_Location_Captured_At__c = fix.capturedAt,
            Lead_Latitude_Snapshot__c = located ? lead.Latitude : null,
            Lead_Longitude_Snapshot__c = located ? lead.Longitude : null,
            Lead_Address_Snapshot__c = formatAddress(lead).abbreviate(255),
            Lead_Geocode_Accuracy__c = located ? lead.GeocodeAccuracy : null,
            Distance_From_Lead_M__c = exact ? (fromLeadKm * 1000).setScale(0, RoundingMode.HALF_UP) : null,
            Distance_Travelled_Km__c = 0,
            Travel_Expense__c = 0,
            // The rate in force now is kept for this visit, so later rate changes do not alter it.
            Rate_Per_Km__c = getTravelRate(),
            // Unique: the database itself rejects a second open visit (double tap, two tabs).
            Open_Visit_Key__c = String.valueOf(userId)
        );

        Savepoint sp = Database.setSavepoint();
        try {
            Database.insert(visit, AccessLevel.USER_MODE);
            LeadCheckInAddressJob.enqueue(visit.Id);
            syncOpenVisit(userId, lead.Id, null);
            return buildResponse(queryVisit(visit.Id));
        } catch (DmlException e) {
            Database.rollback(sp);
            if (e.getDmlType(0) == StatusCode.DUPLICATE_VALUE) {
                throw new FieldSalesException(DUPLICATE_VISIT_ERROR);
            }
            throw e;
        } catch (Exception e) {
            Database.rollback(sp);
            throw e;
        }
    }

    private static CheckInResponse doCheckOut(Check_In__c visit, DeviceFix fix, String notes) {
        Id userId = UserInfo.getUserId();
        if (visit.Salesperson__c != userId) {
            throw new FieldSalesException('This visit was not found or does not belong to you.');
        }
        if (visit.Status__c != STATUS_IN_PROGRESS) {
            throw new FieldSalesException('This visit has already been checked out.');
        }

        Check_In__c updated = new Check_In__c(
            Id = visit.Id,
            Check_Out_Time__c = Datetime.now(),
            Device_Check_Out_Latitude__c = fix.latitude,
            Device_Check_Out_Longitude__c = fix.longitude,
            Check_Out_Accuracy_M__c = fix.accuracy,
            Check_Out_Location_Source__c = fix.source,
            Device_Check_Out_Location_Captured_At__c = fix.capturedAt,
            Status__c = STATUS_COMPLETED,
            Open_Visit_Key__c = null
        );
        if (String.isNotBlank(notes)) {
            updated.TravelNote__c = notes;
        }
        if (visit.Device_Check_In_Latitude__c != null && visit.Device_Check_In_Longitude__c != null) {
            Decimal km = FieldSalesDistanceService.calculate(
                    visit.Device_Check_In_Latitude__c,
                    visit.Device_Check_In_Longitude__c,
                    fix.latitude,
                    fix.longitude
                )
                .distanceKm;
            Decimal rate = visit.Rate_Per_Km__c != null ? visit.Rate_Per_Km__c : getTravelRate();
            updated.Distance_Travelled_Km__c = km;
            updated.Rate_Per_Km__c = rate;
            updated.Travel_Expense__c = calculateTravelExpense(km, rate);
        }
        Database.update(updated, AccessLevel.USER_MODE);
        LeadCheckInAddressJob.enqueue(updated.Id);
        syncOpenVisit(userId, null, null);
        return buildResponse(queryVisit(visit.Id));
    }

    // ---------------------------------------------------------------- Expense

    /** Active Travel rate per km from Field_Sales_Expense_Config__mdt (₹8 today). */
    public static Decimal getTravelRate() {
        if (rateOverride != null) {
            return rateOverride;
        }
        for (Field_Sales_Expense_Config__mdt config : [
            SELECT Rate_Per_Km__c
            FROM Field_Sales_Expense_Config__mdt
            WHERE Active__c = TRUE AND Expense_Type__c = 'Travel'
            ORDER BY DeveloperName
            LIMIT 1
        ]) {
            if (config.Rate_Per_Km__c != null) {
                return config.Rate_Per_Km__c;
            }
        }
        throw new FieldSalesException(NO_RATE_ERROR);
    }

    public static Decimal calculateTravelExpense(Decimal distanceKm, Decimal ratePerKm) {
        if (distanceKm == null || ratePerKm == null) {
            return 0;
        }
        return (distanceKm * ratePerKm).setScale(2, RoundingMode.HALF_UP);
    }

    /** The user's visits on the date at every lead, in order, with the day's totals (sum of each visit's distance and expense). */
    @TestVisible
    private static VisitSummary getDaySummary(Id userId, Date businessDate) {
        VisitSummary summary = new VisitSummary();
        Decimal km = 0;
        Decimal amount = 0;
        for (Check_In__c visit : [
            SELECT Id, Name, Lead__c, Lead__r.Name, Status__c, Check_In_Time__c, Check_Out_Time__c, Distance_Travelled_Km__c, Travel_Expense__c
            FROM Check_In__c
            WHERE Salesperson__c = :userId AND Check_In_Date__c = :businessDate AND Status__c != :STATUS_CANCELLED
            WITH USER_MODE
            ORDER BY Check_In_Time__c ASC, Name ASC
        ]) {
            DayVisit row = new DayVisit();
            row.sequence = summary.visits.size() + 1;
            row.checkInId = visit.Id;
            row.checkInName = visit.Name;
            row.leadId = visit.Lead__c;
            row.leadName = visit.Lead__r == null ? 'Deleted lead' : visit.Lead__r.Name;
            row.status = visit.Status__c;
            row.checkInTime = visit.Check_In_Time__c;
            row.checkOutTime = visit.Check_Out_Time__c;
            row.distanceKm = visit.Distance_Travelled_Km__c == null ? 0 : visit.Distance_Travelled_Km__c;
            row.expense = visit.Travel_Expense__c == null ? 0 : visit.Travel_Expense__c;
            summary.visits.add(row);
            km += row.distanceKm;
            amount += row.expense;
        }
        summary.visitsToday = summary.visits.size();
        summary.distanceKm = km.setScale(2, RoundingMode.HALF_UP);
        summary.expense = amount.setScale(2, RoundingMode.HALF_UP);
        return summary;
    }

    // ---------------------------------------------------------------- User state

    /**
     * Stores the lead of the user's open visit on their User record; the
     * Lead.Check_In_Action__c formula turns it into the header button. Written in
     * system mode because users cannot normally edit fields on their own User record.
     */
    private static void syncOpenVisit(Id userId, Id openLeadId, Id openAccountId) {
        String leadValue = openLeadId == null ? null : String.valueOf(openLeadId);
        String accountValue = openAccountId == null ? null : String.valueOf(openAccountId);
        User current = [SELECT Open_Check_In_Lead__c, Open_Check_In_Account__c FROM User WHERE Id = :userId];
        if (current.Open_Check_In_Lead__c != leadValue || current.Open_Check_In_Account__c != accountValue) {
            Database.update(new User(Id = userId, Open_Check_In_Lead__c = leadValue, Open_Check_In_Account__c = accountValue), AccessLevel.SYSTEM_MODE);
        }
    }

    // ---------------------------------------------------------------- Queries

    private static void validateLeadId(Id leadId) {
        if (leadId == null || leadId.getSobjectType() != Lead.SObjectType) {
            throw new FieldSalesException('Invalid lead record.');
        }
    }

    private static Lead getLead(Id leadId) {
        validateLeadId(leadId);
        List<Lead> leads = [
            SELECT Id, Name, IsConverted, Street, City, State, PostalCode, Country, Latitude, Longitude, GeocodeAccuracy, Geocode_Status__c
            FROM Lead
            WHERE Id = :leadId
            WITH USER_MODE
            LIMIT 1
        ];
        if (leads.isEmpty()) {
            throw new FieldSalesException('Lead not found or you do not have access to it.');
        }
        return leads[0];
    }

    /** The user's open (In Progress) visit on any date; at most one exists (Open_Visit_Key__c is unique). */
    private static Check_In__c findOpenVisit(Id userId) {
        List<Check_In__c> visits = [
            SELECT Id
            FROM Check_In__c
            WHERE Salesperson__c = :userId AND Status__c = :STATUS_IN_PROGRESS
            WITH USER_MODE
            ORDER BY Check_In_Time__c DESC, Name DESC
            LIMIT 1
        ];
        return visits.isEmpty() ? null : queryVisit(visits[0].Id);
    }

    private static Check_In__c queryVisit(Id checkInId) {
        List<Check_In__c> visits = [
            SELECT
                Id,
                Name,
                Status__c,
                Lead__c,
                Lead__r.Name,
                Account__c,
                Salesperson__c,
                Check_In_Date__c,
                Check_In_Time__c,
                Check_Out_Time__c,
                Device_Check_In_Latitude__c,
                Device_Check_In_Longitude__c,
                Device_Check_Out_Latitude__c,
                Device_Check_Out_Longitude__c,
                Check_In_Address__c,
                Check_Out_Address__c,
                Lead_Latitude_Snapshot__c,
                Lead_Longitude_Snapshot__c,
                Lead_Geocode_Accuracy__c,
                Distance_From_Lead_M__c,
                Distance_Travelled_Km__c,
                Rate_Per_Km__c,
                Travel_Expense__c
            FROM Check_In__c
            WHERE Id = :checkInId
            WITH USER_MODE
            LIMIT 1
        ];
        return visits.isEmpty() ? null : visits[0];
    }

    // ---------------------------------------------------------------- Mapping

    private static CheckInResponse buildResponse(Check_In__c visit) {
        CheckInResponse response = new CheckInResponse();
        response.checkInId = visit.Id;
        response.checkInName = visit.Name;
        response.leadId = visit.Lead__c;
        response.leadName = visitName(visit);
        response.status = visit.Status__c;
        response.checkInTime = visit.Check_In_Time__c;
        response.checkOutTime = visit.Check_Out_Time__c;
        response.checkInLatitude = visit.Device_Check_In_Latitude__c;
        response.checkInLongitude = visit.Device_Check_In_Longitude__c;
        response.checkInAddress = visit.Check_In_Address__c;
        response.checkOutLatitude = visit.Device_Check_Out_Latitude__c;
        response.checkOutLongitude = visit.Device_Check_Out_Longitude__c;
        response.checkOutAddress = visit.Check_Out_Address__c;
        response.leadLatitude = visit.Lead_Latitude_Snapshot__c;
        response.leadLongitude = visit.Lead_Longitude_Snapshot__c;
        response.distanceFromLeadM = visit.Distance_From_Lead_M__c;
        response.leadLocationLevel = visit.Lead_Latitude_Snapshot__c == null ? LEVEL_NONE : locationLevel(visit.Lead_Geocode_Accuracy__c);
        response.distanceKm = visit.Distance_Travelled_Km__c == null ? 0 : visit.Distance_Travelled_Km__c;
        response.ratePerKm = visit.Rate_Per_Km__c;
        response.expense = visit.Travel_Expense__c == null ? 0 : visit.Travel_Expense__c;
        return response;
    }

    private static String visitName(Check_In__c visit) {
        if (visit.Lead__r != null) {
            return visit.Lead__r.Name;
        }
        // Account name is intentionally not queried in this user-mode Lead flow:
        // a salesperson can have an open Account visit without Account read access.
        return visit.Account__c != null ? 'an Account' : 'a deleted record';
    }

    public static final String LEVEL_EXACT = 'exact';
    public static final String LEVEL_PIN = 'pin';
    public static final String LEVEL_AREA = 'area';
    public static final String LEVEL_CITY = 'city';
    public static final String LEVEL_STATE = 'state';

    /** The lead has no Salesforce coordinates (its address was not geocoded). */
    public static final String LEVEL_NONE = 'none';

    /**
     * Check-in needs a Street or a City (State and PIN Code are optional). A lead with
     * only a State, Country or PIN Code, or no address, is told exactly what to add.
     */
    @TestVisible
    private static String addressProblem(Lead lead) {
        if (String.isNotBlank(lead.Street) || String.isNotBlank(lead.City)) {
            return null;
        }
        if (String.isNotBlank(lead.State)) {
            return 'This lead\'s address has only the state (' + lead.State.trim() + '). Add the City (or Street) before checking in.';
        }
        if (String.isNotBlank(lead.Country)) {
            return 'This lead\'s address has only the country (' + lead.Country.trim() + '). Add the City (or Street) before checking in.';
        }
        if (String.isNotBlank(lead.PostalCode)) {
            return 'This lead\'s address has only the PIN Code (' + lead.PostalCode.trim() + '). Add the City (or Street) before checking in.';
        }
        return 'The address is empty. Add the lead\'s City (or Street) before checking in.';
    }

    public static final String GEOCODE_NOT_FOUND = 'Not Found';

    /**
     * What to tell the salesperson when the lead has no map point. Check In is still
     * allowed (a City or Street is enough); only the distance from the lead is missing.
     */
    @TestVisible
    private static String mapMessage(Lead lead) {
        if (addressProblem(lead) != null || FieldSalesDistanceService.isValidCoordinate(lead.Latitude, lead.Longitude)) {
            return null;
        }
        if (lead.Geocode_Status__c == GEOCODE_NOT_FOUND) {
            String place = String.join(nonBlank(new List<String>{ lead.Street, lead.City, lead.State }), ', ');
            return 'This lead\'s address (' + place + ') was not found on the map. Correct the spelling of the City and Street, save the lead, then check in.';
        }
        if (lead.Geocode_Status__c == 'Pending') {
            return 'Locating this address on the map… This usually takes a few seconds.';
        }
        if (lead.Geocode_Status__c == 'Error') {
            return 'This lead\'s address could not be looked up on the map right now. Save the address again to retry.';
        }
        return 'This lead is not on the map yet. Save the address again to locate it.';
    }

    /** The map lookup found nothing for this address (and it has no coordinates): Check In is blocked until it is corrected. */
    private static Boolean isAddressNotFound(Lead lead) {
        return lead.Geocode_Status__c == GEOCODE_NOT_FOUND && !FieldSalesDistanceService.isValidCoordinate(lead.Latitude, lead.Longitude);
    }

    private static List<String> nonBlank(List<String> values) {
        List<String> result = new List<String>();
        for (String value : values) {
            if (String.isNotBlank(value)) {
                result.add(value.trim());
            }
        }
        return result;
    }

    /** Map level of the lead itself: none when Salesforce has not placed it, else from its geocode accuracy. */
    private static String leadLevel(Lead lead) {
        return FieldSalesDistanceService.isValidCoordinate(lead.Latitude, lead.Longitude) ? locationLevel(lead.GeocodeAccuracy) : LEVEL_NONE;
    }

    /**
     * How precise Salesforce's geocode of the lead address is (Lead.GeocodeAccuracy).
     * Blank accuracy (coordinates entered by hand) counts as exact.
     */
    @TestVisible
    private static String locationLevel(String geocodeAccuracy) {
        switch on geocodeAccuracy {
            when 'Zip' {
                return LEVEL_PIN;
            }
            when 'Neighborhood' {
                return LEVEL_AREA;
            }
            when 'City', 'County', 'Unknown' {
                return LEVEL_CITY;
            }
            when 'State' {
                return LEVEL_STATE;
            }
            when else {
                return LEVEL_EXACT;
            }
        }
    }

    /** Label for an approximate lead location, e.g. "West Bengal · state level"; null when exact. */
    private static String locationLabel(Lead lead, String level) {
        if (level == LEVEL_STATE) {
            return firstNonBlank(lead.State, lead.Country) + ' · state level';
        }
        if (level == LEVEL_CITY) {
            return firstNonBlank(lead.City, lead.State) + ' · city level';
        }
        if (level == LEVEL_AREA) {
            return firstNonBlank(lead.City, lead.State) + ' · area level';
        }
        if (level == LEVEL_PIN) {
            return firstNonBlank(lead.PostalCode, lead.City) + ' · PIN code level';
        }
        return null;
    }

    private static String firstNonBlank(String first, String second) {
        return String.isNotBlank(first) ? first.trim() : (String.isNotBlank(second) ? second.trim() : 'Lead');
    }

    private static String formatAddress(Lead lead) {
        List<String> parts = new List<String>();
        for (String part : new List<String>{ lead.Street, lead.City, lead.State, lead.PostalCode, lead.Country }) {
            if (String.isNotBlank(part)) {
                parts.add(part.trim());
            }
        }
        return String.join(parts, ', ');
    }

    /** True when the user has the object and field access the feature needs (Akash_Lead_Check_In_User permission set). */
    @TestVisible
    private static Boolean hasCheckInAccess() {
        DescribeSObjectResult visits = Check_In__c.SObjectType.getDescribe();
        return visits.isAccessible() &&
            visits.isCreateable() &&
            visits.fields.getMap().get('status__c').getDescribe().isAccessible() &&
            visits.fields.getMap().get('lead_latitude_snapshot__c').getDescribe().isAccessible();
    }

    /** Business-rule messages pass through; anything unexpected becomes a generic message. */
    private static AuraHandledException toAuraException(Exception e) {
        String message = e instanceof FieldSalesException ? e.getMessage() : GENERIC_ERROR;
        if (!(e instanceof FieldSalesException)) {
            if (!hasCheckInAccess()) {
                message = NO_ACCESS_ERROR;
            }
            System.debug(LoggingLevel.ERROR, 'Lead check-in failure: ' + e.getMessage() + '\n' + e.getStackTraceString());
        }
        AuraHandledException auraException = new AuraHandledException(message);
        auraException.setMessage(message);
        return auraException;
    }
}