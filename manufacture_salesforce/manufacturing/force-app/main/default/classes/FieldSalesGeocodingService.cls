/**
 * Converts GPS coordinates to a readable place name (reverse geocoding).
 *
 * Uses OpenStreetMap Nominatim (no API key). Their usage policy requires an
 * identifying User-Agent and at most ~1 request per second, which suits a
 * small field team. To move to Google later, replace reverseGeocode() only.
 */
public with sharing class FieldSalesGeocodingService {
    private static final String ENDPOINT = 'https://nominatim.openstreetmap.org/reverse';
    private static final String USER_AGENT = 'AkashManufacturing-LeadCheckIn/1.0 (Salesforce; cloudvandana.com)';
    private static final Integer MAX_LENGTH = 255;

    /**
     * Place name for the coordinates, or null when the lookup fails.
     * Never throws, so a geocoding outage cannot break check-in.
     */
    public static String reverseGeocode(Decimal latitude, Decimal longitude) {
        if (!FieldSalesDistanceService.isValidCoordinate(latitude, longitude)) {
            return null;
        }
        try {
            HttpRequest request = new HttpRequest();
            request.setEndpoint(
                ENDPOINT +
                    '?format=jsonv2&zoom=18&addressdetails=0&accept-language=en' +
                    '&lat=' +
                    latitude.toPlainString() +
                    '&lon=' +
                    longitude.toPlainString()
            );
            request.setMethod('GET');
            request.setHeader('User-Agent', USER_AGENT);
            request.setTimeout(10000);

            HttpResponse response = new Http().send(request);
            if (response.getStatusCode() != 200) {
                System.debug(LoggingLevel.WARN, 'Reverse geocoding failed: HTTP ' + response.getStatusCode());
                return null;
            }
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
            return shorten((String) body.get('display_name'));
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Reverse geocoding failed: ' + e.getMessage());
            return null;
        }
    }

    /** Drops the trailing country and fits the 255-character field. */
    @TestVisible
    private static String shorten(String displayName) {
        if (String.isBlank(displayName)) {
            return null;
        }
        String name = displayName.trim().removeEnd(', India').removeEnd(', भारत');
        return name.abbreviate(MAX_LENGTH);
    }
}