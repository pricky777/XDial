package config

// ScenarioRoutesOnlyDirect reports whether every route the scenario would use
// leaves through Direct, so running it inside the tunnel changes nothing for
// the traffic. It follows the generator's target set: bindings on missing or
// disabled rule sets do not count. Anything that might not be Direct counts as
// a tunnel route: subscriptions, groups, missing lines, and an unfinished
// scenario without a default route.
func ScenarioRoutesOnlyDirect(profile *Profile, scenario *Scenario) bool {
	if profile == nil || scenario == nil {
		return false
	}
	if scenario.DefaultLineID == "" && scenario.DefaultSubscriptionID == "" {
		return false
	}
	lineIDs, subscriptionIDs := effectiveActiveTargetIDs(profile, scenario)
	if len(subscriptionIDs) != 0 {
		return false
	}
	for id := range lineIDs {
		line := profile.FindLine(id)
		if line == nil {
			if id == builtinDirectLineID {
				continue
			}
			return false
		}
		if line.Type != LineTypeDirect {
			return false
		}
	}
	return true
}
