@IsTest
private class FieldSalesDistanceServiceTest {
    @IsTest
    static void identicalCoordinatesAreZeroKm() {
        Assert.areEqual(0, FieldSalesDistanceService.haversineKm(23.2324, 87.8615, 23.2324, 87.8615).setScale(6));
    }

    @IsTest
    static void oneDegreeLongitudeAtEquator() {
        // 2 * pi * 6371 / 360 = 111.19 km
        FieldSalesDistanceService.DistanceResult result = FieldSalesDistanceService.calculate(0, 0, 0, 1);
        Assert.areEqual(111.19, result.distanceKm);
        Assert.areEqual(FieldSalesDistanceService.METHOD_HAVERSINE, result.calculationMethod);
    }

    @IsTest
    static void bardhamanToKolkataIsAboutNinetyKm() {
        // Bardhaman (23.2324, 87.8615) -> Kolkata (22.5726, 88.3639): ~89 km straight line
        Decimal km = FieldSalesDistanceService.haversineKm(23.2324, 87.8615, 22.5726, 88.3639);
        Assert.isTrue(km > 85 && km < 92, 'Unexpected distance: ' + km);
    }

    @IsTest
    static void distanceIsSymmetric() {
        Decimal there = FieldSalesDistanceService.haversineKm(22.5, 88.3, 22.7, 88.1);
        Decimal back = FieldSalesDistanceService.haversineKm(22.7, 88.1, 22.5, 88.3);
        Assert.areEqual(there.setScale(6), back.setScale(6));
    }

    @IsTest
    static void antipodalPointsDoNotFail() {
        Decimal km = FieldSalesDistanceService.haversineKm(0, 0, 0, 180);
        Assert.areEqual(20015.09, km.setScale(2));
    }

    @IsTest
    static void validatesCoordinateRanges() {
        Assert.isTrue(FieldSalesDistanceService.isValidCoordinate(90, 180));
        Assert.isTrue(FieldSalesDistanceService.isValidCoordinate(-90, -180));
        Assert.isFalse(FieldSalesDistanceService.isValidCoordinate(90.1, 0));
        Assert.isFalse(FieldSalesDistanceService.isValidCoordinate(0, -180.1));
        Assert.isFalse(FieldSalesDistanceService.isValidCoordinate(null, 10));
        Assert.isFalse(FieldSalesDistanceService.isValidCoordinate(10, null));
    }

    @IsTest
    static void calculateRejectsInvalidCoordinates() {
        try {
            FieldSalesDistanceService.calculate(100, 0, 0, 0);
            Assert.fail('Expected FieldSalesException');
        } catch (FieldSalesException e) {
            Assert.isTrue(e.getMessage().contains('Start'), e.getMessage());
        }
    }

    @IsTest
    static void providerCanBeReplaced() {
        FieldSalesDistanceService.provider = new FixedProvider();
        FieldSalesDistanceService.DistanceResult result = FieldSalesDistanceService.calculate(0, 0, 0, 1);
        Assert.areEqual(12.35, result.distanceKm);
        Assert.areEqual(FieldSalesDistanceService.METHOD_GOOGLE_ROUTES, result.calculationMethod);
    }

    private class FixedProvider implements FieldSalesDistanceService.DistanceProvider {
        public Decimal distanceKm(Decimal fromLat, Decimal fromLon, Decimal toLat, Decimal toLon) {
            return 12.3456;
        }
        public String calculationMethod() {
            return FieldSalesDistanceService.METHOD_GOOGLE_ROUTES;
        }
    }
}