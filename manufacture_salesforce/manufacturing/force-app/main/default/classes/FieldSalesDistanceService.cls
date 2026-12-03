/**
 * Calculates the distance between two GPS points (check-in, check-out, lead address).
 *
 * Version 1 uses straight-line (Haversine) distance. The provider is isolated
 * behind DistanceProvider so a Google Routes provider can be plugged in later
 * without changing the check-in controller or the business objects.
 */
public with sharing class FieldSalesDistanceService {
    public static final String METHOD_HAVERSINE = 'HAVERSINE';
    public static final String METHOD_GOOGLE_ROUTES = 'GOOGLE_ROUTES';

    private static final Double EARTH_RADIUS_KM = 6371.0;

    public interface DistanceProvider {
        Decimal distanceKm(Decimal fromLat, Decimal fromLon, Decimal toLat, Decimal toLon);
        String calculationMethod();
    }

    public class HaversineProvider implements DistanceProvider {
        public Decimal distanceKm(Decimal fromLat, Decimal fromLon, Decimal toLat, Decimal toLon) {
            return haversineKm(fromLat, fromLon, toLat, toLon);
        }

        public String calculationMethod() {
            return METHOD_HAVERSINE;
        }
    }

    public class DistanceResult {
        public Decimal distanceKm;
        public String calculationMethod;
    }

    @TestVisible
    private static DistanceProvider provider = new HaversineProvider();

    /** Method the current provider uses (HAVERSINE now, GOOGLE_ROUTES later). */
    public static String calculationMethod() {
        return provider.calculationMethod();
    }

    /**
     * Distance between two points in km, rounded to 2 decimals.
     */
    public static DistanceResult calculate(Decimal fromLat, Decimal fromLon, Decimal toLat, Decimal toLon) {
        validateCoordinates(fromLat, fromLon, 'Start');
        validateCoordinates(toLat, toLon, 'End');

        DistanceResult result = new DistanceResult();
        result.distanceKm = provider.distanceKm(fromLat, fromLon, toLat, toLon).setScale(2, RoundingMode.HALF_UP);
        result.calculationMethod = provider.calculationMethod();
        return result;
    }

    /**
     * Great-circle distance in km (unrounded).
     */
    public static Decimal haversineKm(Decimal lat1, Decimal lon1, Decimal lat2, Decimal lon2) {
        Double lat1Rad = toRadians(lat1.doubleValue());
        Double lat2Rad = toRadians(lat2.doubleValue());
        Double dLat = toRadians(lat2.doubleValue() - lat1.doubleValue());
        Double dLon = toRadians(lon2.doubleValue() - lon1.doubleValue());

        Double a = Math.pow(Math.sin(dLat / 2), 2) + Math.cos(lat1Rad) * Math.cos(lat2Rad) * Math.pow(Math.sin(dLon / 2), 2);
        a = Math.min(1.0, Math.max(0.0, a));

        Double c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
        return Decimal.valueOf(EARTH_RADIUS_KM * c);
    }

    public static Boolean isValidCoordinate(Decimal latitude, Decimal longitude) {
        return latitude != null && longitude != null && latitude >= -90 && latitude <= 90 && longitude >= -180 && longitude <= 180;
    }

    public static void validateCoordinates(Decimal latitude, Decimal longitude, String label) {
        if (!isValidCoordinate(latitude, longitude)) {
            throw new FieldSalesException(label + ' location is missing or invalid.');
        }
    }

    private static Double toRadians(Double degrees) {
        return degrees * Math.PI / 180.0;
    }
}