package mobile

import (
	"encoding/json"
	"reflect"
	"testing"
)

const wifiVPNProfile = `{
	"lines": [
		{"id": "direct", "type": "direct", "enabled": true},
		{"id": "vpn", "type": "vpn", "enabled": true},
		{"id": "lan", "type": "direct", "enabled": false},
		{"id": "pick", "type": "selector", "enabled": true, "group_members": ["direct"]}
	],
	"rule_sets": [
		{"id": "intranet", "name": "Intranet", "type": "manual", "enabled": true},
		{"id": "retired", "name": "Retired", "type": "manual", "enabled": false}
	],
	"subscriptions": [{"id": "sub", "name": "Sub", "enabled": true}],
	"scenarios": [
		{"id": "office", "match_ssids": [" Office ", "Office-5G", ""], "default_line_id": "direct",
		 "bindings": [{"rule_set_id": "retired", "line_id": "vpn"}, {"rule_set_id": "intranet", "line_id": "lan"}]},
		{"id": "lab", "match_ssids": ["Lab", "Office"], "default_line_id": "direct",
		 "bindings": [{"rule_set_id": "intranet", "line_id": "vpn"}]},
		{"id": "cafe", "match_ssids": ["Cafe"], "default_line_id": "direct"},
		{"id": "home", "match_ssids": ["Home"], "default_subscription_id": "sub"},
		{"id": "draft", "match_ssids": ["Draft"]},
		{"id": "grouped", "match_ssids": ["Grouped"], "default_line_id": "pick"},
		{"id": "roaming", "default_line_id": "direct"}
	],
	"active_scenario_id": "office"
}`

func decodeWiFiVPNPolicy(t *testing.T, profile, modes string, automatic bool) wifiVPNPolicy {
	t.Helper()
	return decodeWiFiVPNPolicyAtPlace(t, profile, modes, automatic, "")
}

func decodeWiFiVPNPolicyAtPlace(t *testing.T, profile, modes string, automatic bool, place string) wifiVPNPolicy {
	t.Helper()
	raw, err := WiFiVPNPolicy(profile, modes, automatic, place)
	if err != nil {
		t.Fatal(err)
	}
	var policy wifiVPNPolicy
	if err = json.Unmarshal([]byte(raw), &policy); err != nil {
		t.Fatal(err)
	}
	return policy
}

func TestWiFiVPNPolicyTurnsVPNOffOnlyWhereScenarioIsDirect(t *testing.T) {
	modes := `{"lab": "off", "cafe": "keep", "grouped": "later", "gone": "off"}`
	policy := decodeWiFiVPNPolicy(t, wifiVPNProfile, modes, true)
	// "Office" stays with the first scenario that lists it, as PickScenario does.
	if want := []string{"Office", "Office-5G", "Lab"}; !reflect.DeepEqual(policy.DisconnectSSIDs, want) {
		t.Fatalf("disconnect SSIDs %v, want %v", policy.DisconnectSSIDs, want)
	}
	want := []wifiVPNScenario{
		{ID: "office", Mode: "auto", WiFi: []string{"Office", "Office-5G"}, DirectOnly: true, Standby: true, VPNOff: true},
		{ID: "lab", Mode: "off", WiFi: []string{"Lab"}, DirectOnly: false, Standby: true, VPNOff: true},
		{ID: "cafe", Mode: "keep", WiFi: []string{"Cafe"}, DirectOnly: true, VPNOff: false},
		{ID: "home", Mode: "auto", WiFi: []string{"Home"}, DirectOnly: false, VPNOff: false},
		{ID: "draft", Mode: "auto", WiFi: []string{"Draft"}, DirectOnly: false, VPNOff: false},
		{ID: "grouped", Mode: "auto", WiFi: []string{"Grouped"}, DirectOnly: false, VPNOff: false},
		{ID: "roaming", Mode: "auto", WiFi: []string{}, DirectOnly: true, VPNOff: false},
	}
	if !reflect.DeepEqual(policy.Scenarios, want) {
		t.Fatalf("scenarios %+v\nwant %+v", policy.Scenarios, want)
	}
}

func TestWiFiVPNPolicyFollowsTheScenarioAPlaceSelects(t *testing.T) {
	modes := `{"lab": "off", "cafe": "keep"}`
	// A place selecting "home", which needs the VPN, outranks every Wi-Fi match.
	home := decodeWiFiVPNPolicyAtPlace(t, wifiVPNProfile, modes, true, "home")
	if len(home.DisconnectSSIDs) != 0 {
		t.Fatalf("another scenario's place must keep the VPN on: %v", home.DisconnectSSIDs)
	}
	for _, scenario := range home.Scenarios {
		if scenario.VPNOff {
			t.Fatalf("scenario %q turns the VPN off while a place selects home", scenario.ID)
		}
		if want := scenario.ID == "office" || scenario.ID == "lab"; scenario.Standby != want {
			t.Fatalf("place changed standby eligibility for %q: got %v, want %v", scenario.ID, scenario.Standby, want)
		}
	}
	// The selected scenario's own Wi-Fi still follows its setting.
	office := decodeWiFiVPNPolicyAtPlace(t, wifiVPNProfile, modes, true, "office")
	if want := []string{"Office", "Office-5G"}; !reflect.DeepEqual(office.DisconnectSSIDs, want) {
		t.Fatalf("disconnect SSIDs %v, want %v", office.DisconnectSSIDs, want)
	}
	lab := decodeWiFiVPNPolicyAtPlace(t, wifiVPNProfile, modes, true, "lab")
	if want := []string{"Lab"}; !reflect.DeepEqual(lab.DisconnectSSIDs, want) {
		t.Fatalf("disconnect SSIDs %v, want %v", lab.DisconnectSSIDs, want)
	}
	// A place for a deleted scenario selects nothing; manual selection ignores places.
	gone := decodeWiFiVPNPolicyAtPlace(t, wifiVPNProfile, modes, true, "gone")
	if want := []string{"Office", "Office-5G", "Lab"}; !reflect.DeepEqual(gone.DisconnectSSIDs, want) {
		t.Fatalf("disconnect SSIDs %v, want %v", gone.DisconnectSSIDs, want)
	}
	if manual := decodeWiFiVPNPolicyAtPlace(t, wifiVPNProfile, modes, false, "office"); len(manual.DisconnectSSIDs) != 0 {
		t.Fatalf("manual selection must not turn the VPN off: %v", manual.DisconnectSSIDs)
	}
}

func TestWiFiVPNPolicyKeepsVPNWhenSelectionIsManual(t *testing.T) {
	policy := decodeWiFiVPNPolicy(t, wifiVPNProfile, `{"lab": "off"}`, false)
	if len(policy.DisconnectSSIDs) != 0 {
		t.Fatalf("manual selection must not turn the VPN off: %v", policy.DisconnectSSIDs)
	}
	for _, scenario := range policy.Scenarios {
		if scenario.VPNOff {
			t.Fatalf("scenario %q turns the VPN off with manual selection", scenario.ID)
		}
	}
	if !policy.Scenarios[0].DirectOnly || policy.Scenarios[1].Mode != "off" {
		t.Fatalf("editor facts must not depend on automatic selection: %+v", policy.Scenarios[:2])
	}
}

func TestWiFiVPNPolicyBuiltinDirectAndInvalidInput(t *testing.T) {
	profile := `{"lines": [], "scenarios": [
		{"id": "office", "match_ssids": ["Office"], "default_line_id": "direct"},
		{"id": "ghost", "match_ssids": ["Ghost"], "default_line_id": "missing"}
	], "active_scenario_id": "office"}`
	policy := decodeWiFiVPNPolicy(t, profile, "", true)
	if !reflect.DeepEqual(policy.DisconnectSSIDs, []string{"Office"}) || policy.Scenarios[1].DirectOnly {
		t.Fatalf("builtin Direct or missing line misjudged: %+v", policy)
	}
	if _, err := WiFiVPNPolicy("{", "", true, ""); err == nil {
		t.Fatal("invalid profile accepted")
	}
	if _, err := WiFiVPNPolicy(profile, `["off"]`, true, ""); err == nil {
		t.Fatal("invalid modes accepted")
	}
	empty := decodeWiFiVPNPolicy(t, `{"lines": [], "scenarios": [], "active_scenario_id": ""}`, "{}", true)
	if empty.DisconnectSSIDs == nil || empty.Scenarios == nil {
		t.Fatal("empty policy must encode empty lists, not null")
	}
}
