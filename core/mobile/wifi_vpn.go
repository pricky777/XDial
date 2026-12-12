package mobile

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/kafeifei/xdial/core/config"
)

// What a scenario does to the VPN on its registered Wi-Fi networks. Auto turns
// the VPN off only when every route of the scenario is Direct.
const (
	WiFiVPNAuto = "auto"
	WiFiVPNOff  = "off"
	WiFiVPNKeep = "keep"
)

type wifiVPNScenario struct {
	ID         string   `json:"id"`
	Mode       string   `json:"mode"`
	WiFi       []string `json:"wifi"`
	DirectOnly bool     `json:"direct_only"`
	Standby    bool     `json:"standby"`
	VPNOff     bool     `json:"vpn_off"`
}

type wifiVPNPolicy struct {
	DisconnectSSIDs []string          `json:"disconnect_ssids"`
	Scenarios       []wifiVPNScenario `json:"scenarios"`
}

// WiFiVPNPolicy lists the Wi-Fi networks on which the system should keep the
// VPN disconnected, plus each scenario's Wi-Fi names and reasoning for the
// editor. modesJSON maps scenario IDs to auto/off/keep; missing or unknown
// modes mean auto. A Wi-Fi name belongs to the first scenario that lists it, as
// in PickScenario. With automatic selection off the scenario no longer follows
// the Wi-Fi, so no network turns the VPN off.
//
// placeScenarioID is the scenario a saved place selects right now, or empty.
// Automatic selection prefers it over any Wi-Fi match, so while it is set only
// that scenario's own Wi-Fi networks can turn the VPN off: on another
// scenario's Wi-Fi the place scenario is the one that runs.
func WiFiVPNPolicy(profileJSON, modesJSON string, automatic bool, placeScenarioID string) (string, error) {
	profile, err := config.ParseRuntimeProfile([]byte(profileJSON))
	if err != nil {
		return "", fmt.Errorf("invalid profile")
	}
	modes := map[string]string{}
	if strings.TrimSpace(modesJSON) != "" {
		if err = json.Unmarshal([]byte(modesJSON), &modes); err != nil {
			return "", fmt.Errorf("invalid Wi-Fi VPN modes")
		}
	}
	// A place pointing at a deleted scenario selects nothing, as on the device.
	place := ""
	for index := range profile.Scenarios {
		if automatic && placeScenarioID != "" && profile.Scenarios[index].ID == placeScenarioID {
			place = placeScenarioID
			break
		}
	}
	policy := wifiVPNPolicy{DisconnectSSIDs: []string{}, Scenarios: []wifiVPNScenario{}}
	claimed := map[string]bool{}
	for index := range profile.Scenarios {
		scenario := &profile.Scenarios[index]
		mode := modes[scenario.ID]
		if mode != WiFiVPNOff && mode != WiFiVPNKeep {
			mode = WiFiVPNAuto
		}
		owned := []string{}
		for _, name := range scenario.MatchSSIDs {
			name = strings.TrimSpace(name)
			if name == "" || claimed[name] {
				continue
			}
			claimed[name] = true
			owned = append(owned, name)
		}
		entry := wifiVPNScenario{
			ID:         scenario.ID,
			Mode:       mode,
			WiFi:       owned,
			DirectOnly: config.ScenarioRoutesOnlyDirect(profile, scenario),
		}
		// The extension can outlive a place match. Keep the underlying Wi-Fi
		// decision in its catalog even when the current place takes precedence.
		entry.Standby = len(owned) > 0 && (mode == WiFiVPNOff || (mode == WiFiVPNAuto && entry.DirectOnly))
		entry.VPNOff = automatic && entry.Standby && (place == "" || place == scenario.ID)
		if entry.VPNOff {
			policy.DisconnectSSIDs = append(policy.DisconnectSSIDs, owned...)
		}
		policy.Scenarios = append(policy.Scenarios, entry)
	}
	data, err := json.Marshal(policy)
	return string(data), err
}
