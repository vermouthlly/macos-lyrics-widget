package agent

import (
	"os/exec"
	"sort"
	"strconv"
	"strings"
)

const macOSApplicationProcessScript = `tell application "System Events"
	set appRows to {}
	repeat with appProcess in (application processes whose background only is false)
		set appName to name of appProcess
		set bundleID to ""
		try
			set bundleID to bundle identifier of appProcess
		end try
		set unixID to unix id of appProcess
		set isFrontmost to frontmost of appProcess
		set end of appRows to appName & tab & bundleID & tab & unixID & tab & isFrontmost
	end repeat
	set AppleScript's text item delimiters to linefeed
	return appRows as text
end tell`

type desktopCommandRunner interface {
	Run(name string, args ...string) ([]byte, error)
}

type osDesktopCommandRunner struct{}

func (osDesktopCommandRunner) Run(name string, args ...string) ([]byte, error) {
	return exec.Command(name, args...).Output()
}

type desktopProcess struct {
	Name      string
	BundleID  string
	PID       int
	Frontmost bool
}

type desktopProcessStats struct {
	ElapsedSeconds int
	CPUPercent     float64
	MemoryBytes    int64
}

type macOSDesktopSampler struct {
	runner desktopCommandRunner
	limit  int
}

func NewMacOSDesktopSampler() DesktopSampler {
	return macOSDesktopSampler{
		runner: osDesktopCommandRunner{},
		limit:  5,
	}
}

func (s macOSDesktopSampler) Summary() []DesktopAppSummary {
	runner := s.runner
	if runner == nil {
		runner = osDesktopCommandRunner{}
	}

	appOutput, err := runner.Run("osascript", "-e", macOSApplicationProcessScript)
	if err != nil {
		return nil
	}
	apps := parseSystemEventsApplications(string(appOutput))
	if len(apps) == 0 {
		return nil
	}

	statsOutput, err := runner.Run("ps", "-axo", "pid=,etime=,%cpu=,rss=")
	stats := map[int]desktopProcessStats{}
	if err == nil {
		stats = parsePSProcessStats(string(statsOutput))
	}
	if len(stats) == 0 {
		elapsedOutput, elapsedErr := runner.Run("ps", "-axo", "pid=,etimes=")
		if elapsedErr == nil {
			for pid, seconds := range parsePSElapsedSeconds(string(elapsedOutput)) {
				stats[pid] = desktopProcessStats{ElapsedSeconds: seconds}
			}
		}
	}

	items := make([]DesktopAppSummary, 0, len(apps))
	for _, app := range apps {
		if app.Name == "" || app.PID <= 0 {
			continue
		}
		processStats := stats[app.PID]
		items = append(items, DesktopAppSummary{
			AppName:       app.Name,
			BundleID:      app.BundleID,
			DwellSeconds:  processStats.ElapsedSeconds,
			Frontmost:     app.Frontmost,
			CPUPercent:    processStats.CPUPercent,
			MemoryBytes:   processStats.MemoryBytes,
			ActivityScore: desktopActivityScore(app, processStats),
		})
	}

	sort.SliceStable(items, func(i, j int) bool {
		if items[i].ActivityScore == items[j].ActivityScore {
			if items[i].Frontmost != items[j].Frontmost {
				return items[i].Frontmost
			}
			if items[i].DwellSeconds == items[j].DwellSeconds {
				return items[i].AppName < items[j].AppName
			}
			return items[i].DwellSeconds > items[j].DwellSeconds
		}
		return items[i].ActivityScore > items[j].ActivityScore
	})

	limit := s.limit
	if limit <= 0 {
		limit = 5
	}
	if len(items) > limit {
		items = items[:limit]
	}
	return items
}

func parseSystemEventsApplications(output string) []desktopProcess {
	lines := strings.Split(output, "\n")
	apps := make([]desktopProcess, 0, len(lines))
	for _, line := range lines {
		fields := strings.Split(line, "\t")
		if len(fields) < 3 {
			continue
		}
		pid, err := strconv.Atoi(strings.TrimSpace(fields[2]))
		if err != nil {
			continue
		}
		frontmost := false
		if len(fields) >= 4 {
			frontmost = strings.EqualFold(strings.TrimSpace(fields[3]), "true")
		}
		apps = append(apps, desktopProcess{
			Name:      strings.TrimSpace(fields[0]),
			BundleID:  strings.TrimSpace(fields[1]),
			PID:       pid,
			Frontmost: frontmost,
		})
	}
	return apps
}

func parsePSElapsedSeconds(output string) map[int]int {
	elapsed := make(map[int]int)
	for _, line := range strings.Split(output, "\n") {
		fields := strings.Fields(line)
		if len(fields) != 2 {
			continue
		}
		pid, pidErr := strconv.Atoi(fields[0])
		seconds, secondsErr := parsePSElapsedTime(fields[1])
		if pidErr != nil || secondsErr != nil {
			continue
		}
		elapsed[pid] = seconds
	}
	return elapsed
}

func parsePSProcessStats(output string) map[int]desktopProcessStats {
	stats := make(map[int]desktopProcessStats)
	for _, line := range strings.Split(output, "\n") {
		fields := strings.Fields(line)
		if len(fields) != 4 {
			continue
		}
		pid, pidErr := strconv.Atoi(fields[0])
		elapsed, elapsedErr := parsePSElapsedTime(fields[1])
		cpu, cpuErr := strconv.ParseFloat(strings.TrimSuffix(fields[2], "%"), 64)
		rssKB, rssErr := strconv.Atoi(fields[3])
		if pidErr != nil || elapsedErr != nil || cpuErr != nil || rssErr != nil {
			continue
		}
		stats[pid] = desktopProcessStats{
			ElapsedSeconds: elapsed,
			CPUPercent:     cpu,
			MemoryBytes:    int64(rssKB) * 1024,
		}
	}
	return stats
}

func desktopActivityScore(app desktopProcess, stats desktopProcessStats) float64 {
	score := stats.CPUPercent * 100
	score += float64(stats.MemoryBytes) / (20 * 1024 * 1024)
	if app.Frontmost {
		score += 10000
	}
	return score
}

func parsePSElapsedTime(value string) (int, error) {
	daySplit := strings.Split(value, "-")
	days := 0
	timeValue := value
	if len(daySplit) == 2 {
		parsedDays, err := strconv.Atoi(daySplit[0])
		if err != nil {
			return 0, err
		}
		days = parsedDays
		timeValue = daySplit[1]
	}

	parts := strings.Split(timeValue, ":")
	seconds := days * 24 * 60 * 60
	switch len(parts) {
	case 2:
		minutes, err := strconv.Atoi(parts[0])
		if err != nil {
			return 0, err
		}
		secs, err := strconv.Atoi(parts[1])
		if err != nil {
			return 0, err
		}
		return seconds + minutes*60 + secs, nil
	case 3:
		hours, err := strconv.Atoi(parts[0])
		if err != nil {
			return 0, err
		}
		minutes, err := strconv.Atoi(parts[1])
		if err != nil {
			return 0, err
		}
		secs, err := strconv.Atoi(parts[2])
		if err != nil {
			return 0, err
		}
		return seconds + hours*60*60 + minutes*60 + secs, nil
	default:
		return strconv.Atoi(timeValue)
	}
}
