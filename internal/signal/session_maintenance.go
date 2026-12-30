// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"context"
	"errors"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const sessionSweepInterval = time.Hour

// StartSessionMaintenance runs an asynchronous startup sweep to build the
// per-user session index and remove expired/stale session files, then repeats
// hourly until ctx ends. Call once before serving.
func (s *AccountStore) StartSessionMaintenance(ctx context.Context) {
	go func() {
		if _, err := s.sweepSessions(time.Now()); err != nil && !errors.Is(err, context.Canceled) {
			log.Printf("session maintenance sweep failed: %v", err)
		}
		ticker := time.NewTicker(sessionSweepInterval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-ticker.C:
				if _, err := s.sweepSessions(now); err != nil {
					log.Printf("session maintenance sweep failed: %v", err)
				}
			}
		}
	}()
}

func (s *AccountStore) trackSession(user, key, device string) {
	if key == "" {
		return
	}
	user = canonicalUser(user)
	if user == "" {
		return
	}
	s.sessionIndexMu.Lock()
	s.trackSessionLocked(user, key, device)
	s.sessionIndexMu.Unlock()
}

func (s *AccountStore) trackSessionFromSweep(user, key, device string) {
	if key == "" {
		return
	}
	user = canonicalUser(user)
	if user == "" {
		return
	}
	s.sessionIndexMu.Lock()
	if _, deleted := s.sweepDeleted[key]; !deleted {
		s.trackSessionLocked(user, key, device)
	}
	s.sessionIndexMu.Unlock()
}

func (s *AccountStore) trackSessionLocked(user, key, device string) {
	if s.sessionsByUser == nil {
		s.sessionsByUser = make(map[string]map[string]string)
	}
	if s.sessionOwner == nil {
		s.sessionOwner = make(map[string]string)
	}
	if prev, ok := s.sessionOwner[key]; ok && prev != user {
		if owned := s.sessionsByUser[prev]; owned != nil {
			delete(owned, key)
			if len(owned) == 0 {
				delete(s.sessionsByUser, prev)
			}
		}
	}
	owned := s.sessionsByUser[user]
	if owned == nil {
		owned = make(map[string]string)
		s.sessionsByUser[user] = owned
	}
	owned[key] = device
	s.sessionOwner[key] = user
}

func (s *AccountStore) untrackSession(key string) {
	if key == "" {
		return
	}
	s.sessionIndexMu.Lock()
	if s.sweeping {
		if s.sweepDeleted == nil {
			s.sweepDeleted = make(map[string]struct{})
		}
		s.sweepDeleted[key] = struct{}{}
	}
	if owner, ok := s.sessionOwner[key]; ok {
		delete(s.sessionOwner, key)
		if owned := s.sessionsByUser[owner]; owned != nil {
			delete(owned, key)
			if len(owned) == 0 {
				delete(s.sessionsByUser, owner)
			}
		}
	}
	s.sessionIndexMu.Unlock()
}

func (s *AccountStore) takeUserSessions(user, device string) (keys []string, complete bool) {
	user = canonicalUser(user)
	s.sessionIndexMu.Lock()
	defer s.sessionIndexMu.Unlock()
	if owned := s.sessionsByUser[user]; owned != nil {
		for key, dev := range owned {
			if device == "" || dev == device {
				keys = append(keys, key)
				delete(owned, key)
				delete(s.sessionOwner, key)
				if s.sweeping {
					if s.sweepDeleted == nil {
						s.sweepDeleted = make(map[string]struct{})
					}
					s.sweepDeleted[key] = struct{}{}
				}
			}
		}
		if len(owned) == 0 {
			delete(s.sessionsByUser, user)
		}
	}
	return keys, s.sessionIndexReady
}

// removeUserSessions deletes session files belonging to user (or user+device)
// without holding s.mu. Once the startup index sweep completes, this is O(user
// sessions) instead of scanning every session file on disk.
func (s *AccountStore) removeUserSessions(user, device string) error {
	keys, complete := s.takeUserSessions(user, device)
	folder := filepath.Join(s.directory, "sessions")
	for _, key := range keys {
		if err := os.Remove(filepath.Join(folder, key+".json")); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		s.evictSession(key)
	}
	if !complete {
		return s.removeOwnedRecords("sessions", user, device)
	}
	s.evictOwnedSessions(user, device)
	return nil
}

// sweepSessions scans sessions/ outside s.mu, deletes expired or permanently
// invalidated session files (stale SessionVersion, deleted user, or removed
// bound device), and indexes every still-valid session by owner.
// Sessions of temporarily disabled accounts are preserved so re-enabling keeps
// unexpired sessions working.
func (s *AccountStore) sweepSessions(now time.Time) (int, error) {
	folder := filepath.Join(s.directory, "sessions")
	entries, err := os.ReadDir(folder)
	if errors.Is(err, os.ErrNotExist) {
		s.sessionIndexMu.Lock()
		s.sessionIndexReady = true
		s.sessionIndexMu.Unlock()
		return 0, nil
	}
	if err != nil {
		return 0, err
	}

	s.sessionIndexMu.Lock()
	if s.sweeping {
		s.sessionIndexMu.Unlock()
		return 0, nil
	}
	s.sweeping = true
	s.sweepDeleted = make(map[string]struct{})
	s.sessionIndexMu.Unlock()

	completed := false
	defer func() {
		s.sessionIndexMu.Lock()
		s.sweeping = false
		s.sweepDeleted = nil
		if completed {
			s.sessionIndexReady = true
		}
		s.sessionIndexMu.Unlock()
	}()

	nowUnix := now.Unix()
	removed := 0
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || strings.HasPrefix(name, ".") || !strings.HasSuffix(name, ".json") {
			continue
		}
		key := strings.TrimSuffix(name, ".json")
		path := filepath.Join(folder, name)
		var id identity
		if err := readJSON(path, &id); err != nil {
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			// Remove unreadable/corrupt session records (never touches .pending-*).
			_ = os.Remove(path)
			s.evictSessionIfPresent(key)
			s.untrackSession(key)
			removed++
			continue
		}
		if s.sessionFileStale(id, nowUnix) {
			if err := os.Remove(path); err == nil {
				removed++
			}
			s.evictSessionIfPresent(key)
			s.untrackSession(key)
			continue
		}
		s.trackSessionFromSweep(id.User, key, id.Device)
	}
	completed = true
	return removed, nil
}

func (s *AccountStore) sessionFileStale(id identity, nowUnix int64) bool {
	if id.Expires <= nowUnix || !validEmail(id.User) {
		return true
	}
	auth := s.userAuthState(id.User)
	// Preserve unexpired sessions of temporarily disabled accounts.
	if !auth.exists || auth.invited || auth.deleting || auth.sessionVersion != id.Version {
		return true
	}
	if id.Device != "" {
		if _, err := os.Stat(filepath.Join(s.deviceFolder(id.User), id.Device+".json")); errors.Is(err, os.ErrNotExist) {
			return true
		}
	}
	return false
}

// removeUserAssistIndexes removes assist reverse-index files for user by
// reading only user's own device folder (O(user devices)). Falls back to a
// full assist/ scan only if the device folder is missing (interrupted delete
// retry) or contains unreadable records.
func (s *AccountStore) removeUserAssistIndexes(user string) error {
	folder := s.deviceFolder(user)
	entries, err := os.ReadDir(folder)
	if errors.Is(err, os.ErrNotExist) {
		return s.removeOwnedRecords("assist", user, "")
	}
	if err != nil {
		return err
	}
	needsFallback := false
	for _, entry := range entries {
		name := entry.Name()
		if entry.IsDir() || strings.HasPrefix(name, ".") || !strings.HasSuffix(name, ".json") {
			continue
		}
		var dev Device
		if err := readJSON(filepath.Join(folder, name), &dev); err != nil {
			needsFallback = true
			continue
		}
		if dev.AssistID != "" {
			if err := os.Remove(s.assistIndexPath(dev.AssistID)); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	if needsFallback {
		return s.removeOwnedRecords("assist", user, "")
	}
	return nil
}
