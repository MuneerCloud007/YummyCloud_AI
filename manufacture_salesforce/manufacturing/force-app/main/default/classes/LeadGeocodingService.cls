/**
 * Finds a lead's map coordinates from its address with OpenStreetMap Nominatim
 * (forward geocoding). Replaces Salesforce's "Geocodes for Lead Address" rule,
 * which misses many Indian addresses.
 *
 * Nominatim usage policy (https://operations.osmfoundation.org/policies/nominatim/):
 * at most 1 request per second, an identifying User-Agent, results cached (they
 * are stored on the Lead), and a switch to stop the lookups
 * (Lead_Geocoding_Setting__mdt.Default.Active__c).
 *
 * Up to three queries are tried, most specific first, and the first match wins:
 *   1. Street, City, State, PIN Code, Country
 *   2. City, State, PIN Code, Country   (an unknown street or flat number makes query 1 fail)
 *   3. City, State, Country             (a wrong PIN Code makes query 2 fail)
 */
public with sharing class LeadGeocodingService {
    public static final String SOURCE_OPENSTREETMAP = 'OpenStreetMap';
    public static final String SOURCE_MANUAL = 'Manual';
    public static final String STATUS_PENDING = 'Pending';
    public static final String STATUS_FOUND = 'Found';
    public static final String STATUS_NOT_FOUND = 'Not Found';
    public static final String STATUS_ERROR = 'Error';

    private static final String USER_AGENT = 'AkashManufacturing-LeadCheckIn/1.0 (Salesforce; cloudvandana.com)';
    private static final String DEFAULT_ENDPOINT = 'https://nominatim.openstreetmap.org/search';
    /** Policy limit is 1 request per second; keep a margin. */
    @TestVisible
    private static final Integer MIN_INTERVAL_MS = 1100;

    /** Test hook: overrides the custom metadata switch. */
    @TestVisible
    private static Boolean activeOverride;
    /** Time of this transaction's last request (pacing). */
    private static Long lastRequestMs;

    public class Result {
        public Boolean found = false;
        public Boolean error = false;
        /** The callout itself failed (not an HTTP error from OpenStreetMap); worth one retry. */
        public Boolean transient = false;
        public Decimal latitude;
        public Decimal longitude;
        /** Lead.GeocodeAccuracy value (Address, Street, Zip, Neighborhood, City, County, State, Unknown). */
        public String accuracy;
        public String message;
        public Integer requests = 0;
    }

    // ---------------------------------------------------------------- Settings

    private static Lead_Geocoding_Setting__mdt setting {
        get {
            if (setting == null) {
                setting = Lead_Geocoding_Setting__mdt.getInstance('Default');
            }
            return setting;
        }
        set;
    }

    public static Boolean isActive() {
        if (activeOverride != null) {
            return activeOverride;
        }
        return setting != null && setting.Active__c;
    }

    /** A lead is looked up when it has a Street, City or PIN Code (a State or Country alone is not a usable location). */
    public static Boolean isGeocodable(Lead lead) {
        return String.isNotBlank(lead.Street) || String.isNotBlank(lead.City) || String.isNotBlank(lead.PostalCode);
    }

    // ---------------------------------------------------------------- Lookup

    public static Result geocode(Lead lead) {
        Result result = new Result();
        List<List<String>> queries = buildQueries(lead);
        // No country: search the default country (India) first, then the whole world
        // (e.g. "Austin, TX" with an empty country is not in India).
        List<Boolean> passes = String.isBlank(lead.Country) ? new List<Boolean>{ true, false } : new List<Boolean>{ true };
        for (Boolean useDefaultCountry : passes) {
            for (Integer i = 0; i < queries.size(); i++) {
                List<String> query = queries[i];
                HttpResponse response;
                try {
                    response = send(query, lead.Country, useDefaultCountry);
                } catch (Exception e) {
                    result.error = true;
                    result.transient = true;
                    result.message = ('Lookup failed: ' + e.getMessage()).abbreviate(255);
                    return result;
                }
                result.requests++;
                if (response.getStatusCode() != 200) {
                    // 429 / 403 = rate limited or blocked by OpenStreetMap: stop, do not retry immediately.
                    result.error = true;
                    result.message = ('HTTP ' + response.getStatusCode() + ' from OpenStreetMap' + (response.getStatusCode() == 429 ? ' (rate limited)' : '')).abbreviate(255);
                    return result;
                }
                List<Object> places;
                try {
                    places = (List<Object>) JSON.deserializeUntyped(response.getBody());
                } catch (Exception e) {
                    result.error = true;
                    result.message = 'Unexpected response from OpenStreetMap.';
                    return result;
                }
                if (places.isEmpty()) {
                    continue;
                }
                Map<String, Object> place = (Map<String, Object>) places[0];
                Boolean withStreet = String.isNotBlank(lead.Street) && i == 0;
                String placeType = (String) place.get('addresstype');
                result.found = true;
                result.latitude = Decimal.valueOf((String) place.get('lat')).setScale(6, RoundingMode.HALF_UP);
                result.longitude = Decimal.valueOf((String) place.get('lon')).setScale(6, RoundingMode.HALF_UP);
                result.accuracy = accuracyFor(placeType, withStreet);
                result.message = (
                    'Matched ' + String.join(labels(lead, query), ', ') + (useDefaultCountry ? '' : ' (worldwide)') + ' · OpenStreetMap type: ' + placeType
                ).abbreviate(255);
                return result;
            }
        }
        result.message = 'No OpenStreetMap match for this address (' + result.requests + ' ' + (result.requests == 1 ? 'query' : 'queries') + ').';
        return result;
    }

    /** Distinct queries, most specific first. */
    @TestVisible
    private static List<List<String>> buildQueries(Lead lead) {
        List<List<String>> queries = new List<List<String>>();
        addQuery(queries, new List<String>{ lead.Street, lead.City, lead.State, lead.PostalCode, lead.Country });
        if (String.isNotBlank(lead.City)) {
            addQuery(queries, new List<String>{ lead.City, lead.State, lead.PostalCode, lead.Country });
            addQuery(queries, new List<String>{ lead.City, lead.State, lead.Country });
        }
        return queries;
    }

    private static void addQuery(List<List<String>> queries, List<String> parts) {
        List<String> clean = new List<String>();
        for (String part : parts) {
            if (String.isNotBlank(part)) {
                clean.add(part.normalizeSpace());
            }
        }
        if (clean.isEmpty()) {
            return;
        }
        for (List<String> existing : queries) {
            if (existing.equals(clean)) {
                return;
            }
        }
        queries.add(clean);
    }

    private static HttpResponse send(List<String> parts, String country, Boolean useDefaultCountry) {
        pace();
        String endpoint = setting != null && String.isNotBlank(setting.Endpoint__c) ? setting.Endpoint__c : DEFAULT_ENDPOINT;
        String url = endpoint + '?format=jsonv2&limit=1&addressdetails=0&accept-language=en&q=' + EncodingUtil.urlEncode(String.join(parts, ', '), 'UTF-8');
        String code = String.isBlank(country) && !useDefaultCountry ? null : countryCode(country);
        if (code != null) {
            url += '&countrycodes=' + code;
        }
        HttpRequest request = new HttpRequest();
        request.setEndpoint(url);
        request.setMethod('GET');
        request.setHeader('User-Agent', USER_AGENT);
        request.setTimeout(10000);
        return new Http().send(request);
    }

    /** Limit results to India when the lead has no country or an Indian one. */
    private static String countryCode(String country) {
        String code = setting != null && String.isNotBlank(setting.Default_Country_Code__c) ? setting.Default_Country_Code__c.trim().toLowerCase() : 'in';
        if (String.isBlank(country)) {
            return code;
        }
        String value = country.trim().toLowerCase();
        return value == 'india' || value == 'in' || value == 'ind' || value == 'bharat' ? code : null;
    }

    /**
     * Keeps at least MIN_INTERVAL_MS between requests, including the first request
     * of a transaction (the previous transaction may have just made one). Callouts
     * cannot sleep in Apex, so this waits in a short loop; it is a few seconds of
     * CPU per lead at most (async limit 60 s).
     */
    private static void pace() {
        if (Test.isRunningTest()) {
            return;
        }
        Long startFrom = lastRequestMs == null ? System.currentTimeMillis() : lastRequestMs;
        Long readyAt = startFrom + MIN_INTERVAL_MS;
        while (System.currentTimeMillis() < readyAt) {
            // wait (no sleep in Apex)
        }
        lastRequestMs = System.currentTimeMillis();
    }

    /**
     * Lead.GeocodeAccuracy for an OpenStreetMap place type. A building-level match
     * from a query without the street is capped at Neighborhood: it is a nearby
     * place with the same name, not the lead's address.
     */
    @TestVisible
    private static String accuracyFor(String placeType, Boolean withStreet) {
        String type = placeType == null ? '' : placeType.toLowerCase();
        // Points of interest: a station, landmark or shop. Exact only when the street was part of the query.
        Set<String> exact = new Set<String>{
            'house', 'building', 'amenity', 'shop', 'office', 'craft', 'tourism', 'leisure', 'commercial', 'industrial', 'retail', 'place',
            'railway', 'historic', 'man_made', 'aeroway', 'landuse', 'natural'
        };
        if (exact.contains(type)) {
            return withStreet ? 'Address' : 'Neighborhood';
        }
        if (type == 'road' || type == 'street') {
            return withStreet ? 'Street' : 'Neighborhood';
        }
        if (type == 'postcode') {
            return 'Zip';
        }
        if (new Set<String>{ 'suburb', 'neighbourhood', 'quarter', 'city_block', 'residential', 'hamlet', 'isolated_dwelling', 'borough', 'allotments' }.contains(type)) {
            return 'Neighborhood';
        }
        if (new Set<String>{ 'city', 'town', 'village', 'municipality' }.contains(type)) {
            return 'City';
        }
        if (new Set<String>{ 'county', 'state_district', 'district' }.contains(type)) {
            return 'County';
        }
        if (new Set<String>{ 'state', 'region', 'province' }.contains(type)) {
            return 'State';
        }
        return 'Unknown';
    }

    /** Field names of the parts a query used, for the message. */
    private static List<String> labels(Lead lead, List<String> query) {
        List<String> names = new List<String>();
        Map<String, String> fields = new Map<String, String>{
            'Street' => lead.Street,
            'City' => lead.City,
            'State' => lead.State,
            'PIN Code' => lead.PostalCode,
            'Country' => lead.Country
        };
        for (String name : fields.keySet()) {
            String value = fields.get(name);
            if (String.isNotBlank(value) && query.contains(value.normalizeSpace())) {
                names.add(name);
            }
        }
        return names;
    }
}