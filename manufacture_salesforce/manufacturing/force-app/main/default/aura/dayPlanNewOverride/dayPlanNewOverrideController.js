({
    reInit: function (component) {
        // Remove, then re-add on the next tick, so a brand new c-day-plan-new is created.
        component.set('v.show', false);
        window.setTimeout(
            $A.getCallback(function () {
                component.set('v.show', true);
            }),
            0
        );
    }
});