package libbox

import (
	"errors"

	"github.com/kafeifei/xdial/core/recovery"
)

var errNERuleCacheMiss = errors.New("resource has no valid offline cache")

// StartupResult preserves a typed recovery decision across gomobile's error bridge.
type StartupResult struct {
	Value     string
	Message   string
	Retryable bool
}

func startupResult(value string, err error) *StartupResult {
	r := &StartupResult{Value: value}
	if err != nil {
		r.Message = err.Error()
		r.Retryable = recovery.IsTransient(err)
	}
	return r
}

// The host can display Message without exposing the resolver name or resource URL.
type redactedFailure struct {
	message string
	cause   error
}

func (e redactedFailure) Error() string { return e.message }
func (e redactedFailure) Unwrap() error { return e.cause }

// GenerateNESessionResult preserves preparation failure classification for Apple hosts.
func GenerateNESessionResult(profileJSON, server, basePath string) *StartupResult {
	return startupResult(GenerateNESession(profileJSON, server, basePath))
}

// GenerateCachedNESessionResult distinguishes a missing rule cache from a bad
// configuration without downloading anything. Only a cache miss can be deferred
// to the extension's cold start.
func GenerateCachedNESessionResult(profileJSON, server, basePath string) *StartupResult {
	value, err := GenerateCachedNESession(profileJSON, server, basePath)
	result := startupResult(value, err)
	result.Retryable = errors.Is(err, errNERuleCacheMiss)
	return result
}

func GenerateNEConfigResult(profileJSON, server, basePath string) *StartupResult {
	return startupResult(GenerateNEConfig(profileJSON, server, basePath))
}
