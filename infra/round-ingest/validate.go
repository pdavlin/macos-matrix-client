package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// Limits of the ingest API (see README.md). A "char" is a Unicode code point.
const (
	maxEventsBody       = 2 << 20
	maxFeedbackBody     = 12 << 20
	maxDrainBytes       = 50 << 20 // nginx client_max_body_size
	maxEventsPerBatch   = 1000
	maxRecentEvents     = 200
	maxNameLen          = 64
	maxPropKeyLen       = 64
	maxPropsPerObject   = 64
	maxPropStringLen    = 256
	maxDeviceFieldLen   = 64
	maxFeedbackTextLen  = 10000
	maxScreenshotBytes  = 8 << 20
	minTimestampMillis  = 1577836800000 // 2020-01-01T00:00:00Z
	maxTimestampMillis  = 4102444800000 // 2100-01-01T00:00:00Z
	screenshotPNGHeader = "\x89PNG\r\n\x1a\n"
)

var (
	eventNamePattern = regexp.MustCompile(`^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$`)
	propKeyPattern   = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
	uuidPattern      = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
)

// DeviceInfo is the device part of a request. Every stored row has it.
type DeviceInfo struct {
	DeviceID   string `json:"device_id"`
	Platform   string `json:"platform"`
	AppVersion string `json:"app_version"`
	Build      string `json:"build"`
	OSVersion  string `json:"os_version"`
}

// Event is one checked usage event. ID and SessionID are lower case.
type Event struct {
	ID        string                     `json:"id"`
	TS        int64                      `json:"ts"`
	SessionID string                     `json:"session_id"`
	Name      string                     `json:"name"`
	Props     map[string]json.RawMessage `json:"props"`
}

// Feedback is one checked feedback post.
type Feedback struct {
	DeviceInfo
	ID           string
	TS           int64
	Text         string
	Context      map[string]json.RawMessage
	RecentEvents []Event
	Screenshot   []byte
}

type validationError struct {
	msg   string
	index int // index of the bad event, or -1
	id    string
}

func (e *validationError) Error() string { return e.msg }

func invalid(format string, args ...any) *validationError {
	return &validationError{msg: fmt.Sprintf(format, args...), index: -1}
}

func checkDevice(d DeviceInfo) *validationError {
	if d.Platform != "mac" && d.Platform != "ios" {
		return invalid(`platform must be "mac" or "ios"`)
	}
	for _, field := range []struct{ name, value string }{
		{"device_id", d.DeviceID},
		{"app_version", d.AppVersion},
		{"build", d.Build},
		{"os_version", d.OSVersion},
	} {
		if err := checkShortString(field.name, field.value); err != nil {
			return err
		}
	}
	return nil
}

func checkShortString(name, value string) *validationError {
	if strings.TrimSpace(value) == "" {
		return invalid("%s is required", name)
	}
	if !utf8.ValidString(value) || strings.ContainsRune(value, 0) || utf8.RuneCountInString(value) > maxDeviceFieldLen {
		return invalid("%s must be valid text of at most %d chars", name, maxDeviceFieldLen)
	}
	return nil
}

func checkUUID(name, value string) (string, *validationError) {
	if !uuidPattern.MatchString(value) {
		return "", invalid("%s must be a UUID", name)
	}
	return strings.ToLower(value), nil
}

func parseTimestamp(name string, raw json.RawMessage) (int64, *validationError) {
	ts, err := strconv.ParseInt(string(bytes.TrimSpace(raw)), 10, 64)
	if err != nil || ts < minTimestampMillis || ts > maxTimestampMillis {
		return 0, invalid("%s must be an integer of unix milliseconds between 2020 and 2100", name)
	}
	return ts, nil
}

// checkFlatObject checks props and context: a flat object whose values are
// a string of at most 256 chars, a number, a bool, or null.
func checkFlatObject(name string, raw json.RawMessage) (map[string]json.RawMessage, *validationError) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || bytes.Equal(trimmed, []byte("null")) {
		return map[string]json.RawMessage{}, nil
	}
	if trimmed[0] != '{' {
		return nil, invalid("%s must be an object", name)
	}
	var object map[string]json.RawMessage
	if err := json.Unmarshal(trimmed, &object); err != nil {
		return nil, invalid("%s is not valid JSON", name)
	}
	if len(object) > maxPropsPerObject {
		return nil, invalid("%s has more than %d keys", name, maxPropsPerObject)
	}
	for key, value := range object {
		if len(key) > maxPropKeyLen || !propKeyPattern.MatchString(key) {
			return nil, invalid("%s key %q must match %s and be at most %d chars", name, key, propKeyPattern, maxPropKeyLen)
		}
		value = bytes.TrimSpace(value)
		object[key] = value
		switch value[0] {
		case '"':
			var s string
			if err := json.Unmarshal(value, &s); err != nil {
				return nil, invalid("%s.%s is not a valid string", name, key)
			}
			if utf8.RuneCountInString(s) > maxPropStringLen {
				return nil, invalid("%s.%s is longer than %d chars", name, key, maxPropStringLen)
			}
			if strings.ContainsRune(s, 0) {
				return nil, invalid("%s.%s must not contain NUL", name, key)
			}
			// Store the decoded string again, so invalid UTF-8 never reaches jsonb.
			canonical, err := json.Marshal(s)
			if err != nil {
				return nil, invalid("%s.%s is not a valid string", name, key)
			}
			object[key] = canonical
		case 't', 'f', 'n':
			// json.Unmarshal already checked that this is true, false, or null.
		case '{', '[':
			return nil, invalid("%s.%s must not be an object or an array", name, key)
		default:
			var f float64
			if err := json.Unmarshal(value, &f); err != nil {
				return nil, invalid("%s.%s is not a valid number", name, key)
			}
		}
	}
	return object, nil
}

func parseEvent(raw json.RawMessage) (Event, *validationError) {
	var in struct {
		ID        string          `json:"id"`
		TS        json.RawMessage `json:"ts"`
		SessionID string          `json:"session_id"`
		Name      string          `json:"name"`
		Props     json.RawMessage `json:"props"`
	}
	if err := json.Unmarshal(raw, &in); err != nil {
		return Event{}, invalid("the event is not a valid object: %v", err)
	}
	id, verr := checkUUID("id", in.ID)
	if verr != nil {
		return Event{}, verr
	}
	reject := func(e *validationError) (Event, *validationError) {
		e.id = id
		return Event{}, e
	}
	ts, verr := parseTimestamp("ts", in.TS)
	if verr != nil {
		return reject(verr)
	}
	session, verr := checkUUID("session_id", in.SessionID)
	if verr != nil {
		return reject(verr)
	}
	if len(in.Name) > maxNameLen || !eventNamePattern.MatchString(in.Name) {
		return reject(invalid("name must match %s and be at most %d chars", eventNamePattern, maxNameLen))
	}
	props, verr := checkFlatObject("props", in.Props)
	if verr != nil {
		return reject(verr)
	}
	return Event{ID: id, TS: ts, SessionID: session, Name: in.Name, Props: props}, nil
}

func parseEvents(raws []json.RawMessage, limit int, field string) ([]Event, *validationError) {
	if len(raws) > limit {
		return nil, invalid("%s has more than %d events", field, limit)
	}
	events := make([]Event, 0, len(raws))
	for i, raw := range raws {
		event, verr := parseEvent(raw)
		if verr != nil {
			verr.index = i
			verr.msg = fmt.Sprintf("%s[%d]: %s", field, i, verr.msg)
			return nil, verr
		}
		events = append(events, event)
	}
	return events, nil
}

// EventBatch is a checked POST /round/v1/events body.
type EventBatch struct {
	DeviceInfo
	Events []Event
}

func parseEventBatch(body []byte) (EventBatch, *validationError) {
	var in struct {
		DeviceInfo
		Events *[]json.RawMessage `json:"events"`
	}
	if err := json.Unmarshal(body, &in); err != nil {
		return EventBatch{}, invalid("the body is not valid JSON of the right shape: %v", err)
	}
	if verr := checkDevice(in.DeviceInfo); verr != nil {
		return EventBatch{}, verr
	}
	if in.Events == nil {
		return EventBatch{}, invalid("events is required")
	}
	events, verr := parseEvents(*in.Events, maxEventsPerBatch, "events")
	if verr != nil {
		return EventBatch{}, verr
	}
	return EventBatch{DeviceInfo: in.DeviceInfo, Events: events}, nil
}

func parseFeedback(body []byte) (Feedback, *validationError) {
	var in struct {
		DeviceInfo
		ID           string            `json:"id"`
		TS           json.RawMessage   `json:"ts"`
		Text         *string           `json:"text"`
		Context      json.RawMessage   `json:"context"`
		RecentEvents []json.RawMessage `json:"recent_events"`
		Screenshot   string            `json:"screenshot_png_base64"`
	}
	if err := json.Unmarshal(body, &in); err != nil {
		return Feedback{}, invalid("the body is not valid JSON of the right shape: %v", err)
	}
	id, verr := checkUUID("id", in.ID)
	if verr != nil {
		return Feedback{}, verr
	}
	ts, verr := parseTimestamp("ts", in.TS)
	if verr != nil {
		return Feedback{}, verr
	}
	if verr := checkDevice(in.DeviceInfo); verr != nil {
		return Feedback{}, verr
	}
	if in.Text == nil || strings.TrimSpace(*in.Text) == "" {
		return Feedback{}, invalid("text is required")
	}
	if !utf8.ValidString(*in.Text) || strings.ContainsRune(*in.Text, 0) || utf8.RuneCountInString(*in.Text) > maxFeedbackTextLen {
		return Feedback{}, invalid("text must be valid text of at most %d chars", maxFeedbackTextLen)
	}
	context, verr := checkFlatObject("context", in.Context)
	if verr != nil {
		return Feedback{}, verr
	}
	recent, verr := parseEvents(in.RecentEvents, maxRecentEvents, "recent_events")
	if verr != nil {
		return Feedback{}, verr
	}
	var screenshot []byte
	if in.Screenshot != "" {
		if base64.StdEncoding.DecodedLen(len(in.Screenshot)) > maxScreenshotBytes+3 {
			return Feedback{}, invalid("screenshot_png_base64 is larger than %d bytes", maxScreenshotBytes)
		}
		decoded, err := base64.StdEncoding.DecodeString(in.Screenshot)
		if err != nil {
			return Feedback{}, invalid("screenshot_png_base64 is not valid base64")
		}
		if len(decoded) > maxScreenshotBytes {
			return Feedback{}, invalid("screenshot_png_base64 is larger than %d bytes", maxScreenshotBytes)
		}
		if !bytes.HasPrefix(decoded, []byte(screenshotPNGHeader)) {
			return Feedback{}, invalid("screenshot_png_base64 is not a PNG")
		}
		screenshot = decoded
	}
	return Feedback{
		DeviceInfo:   in.DeviceInfo,
		ID:           id,
		TS:           ts,
		Text:         *in.Text,
		Context:      context,
		RecentEvents: recent,
		Screenshot:   screenshot,
	}, nil
}

func millisToTime(ms int64) time.Time { return time.UnixMilli(ms).UTC() }
