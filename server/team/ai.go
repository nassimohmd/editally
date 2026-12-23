package team

import (
	"context"
	"errors"
	"fmt"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// The AI connector: read-only, off unless AI_KEY is set. AI apps that support connectors
// use MCP at /mcp; anything else can read the same data as JSON at /api/ai/….
// The key goes in "Authorization: Bearer <key>", or in the address for apps that can't set headers.

const aiInstructions = `Trimtime shows a video team where its editing time goes, by project.
Time is active time in editing apps (Resolve, Premiere Pro, After Effects, Photoshop, Lightroom), added up for the whole team per project and day.
It is not attendance or working hours, and it is not recorded per person here: a project only lists the names of who worked on it.
A project groups the videos of one shoot; list_projects names them.
Projects the team archived or chose to ignore are left out, also from totals.
Use time_summary for totals over a period, list_projects for every project with its dates and people, and read_log for the daily log.
Dates are YYYY-MM-DD and inclusive. Weeks start on Monday. Everything is read-only.`

type rangeIn struct {
	From string `json:"from,omitempty" jsonschema:"first day, YYYY-MM-DD; default: the Monday of this week"`
	To   string `json:"to,omitempty" jsonschema:"last day, YYYY-MM-DD; default: today"`
}

type summaryIn struct {
	rangeIn
	GroupBy string `json:"group_by,omitempty" jsonschema:"project (default), day, week or month"`
}

type amount struct {
	Label   string  `json:"label"`
	Hours   float64 `json:"hours"`
	Percent float64 `json:"percent"`
}

type summaryOut struct {
	From       string   `json:"from"`
	To         string   `json:"to"`
	TotalHours float64  `json:"total_hours"`
	GroupBy    string   `json:"group_by"`
	Groups     []amount `json:"groups"`
}

type listIn struct {
	NameContains string `json:"name_contains,omitempty" jsonschema:"only projects whose name contains this"`
}

type projectOut struct {
	Name         string   `json:"name"`
	TotalHours   float64  `json:"total_hours"`
	Started      string   `json:"started"`
	LastWorkedOn string   `json:"last_worked_on"`
	People       []string `json:"people"`
	Videos       []string `json:"videos"`
}

type listOut struct {
	Projects []projectOut `json:"projects"`
}

type logIn struct {
	rangeIn
	Project string `json:"project,omitempty" jsonschema:"only projects whose name contains this"`
}

type logLine struct {
	Day     string  `json:"day"`
	Project string  `json:"project"`
	Hours   float64 `json:"hours"`
}

type logOut struct {
	From    string    `json:"from"`
	To      string    `json:"to"`
	Entries []logLine `json:"entries"`
}

func hours(seconds int64) float64 { return math.Round(float64(seconds)/36) / 100 }

func monday(t time.Time) time.Time { return t.AddDate(0, 0, -(int(t.Weekday())+6)%7) }

func (in rangeIn) resolve() (string, string, error) {
	now := time.Now()
	to := in.To
	if to == "" {
		to = now.Format(dayLayout)
	}
	from := in.From
	if from == "" {
		from = monday(now).Format(dayLayout)
	}
	return dayRange(from, to)
}

func contains(name, part string) bool {
	return strings.Contains(normalize(name), normalize(part))
}

func aiSummary(s *Store, in summaryIn) (out summaryOut, err error) {
	if out.From, out.To, err = in.resolve(); err != nil {
		return out, err
	}
	if out.GroupBy = in.GroupBy; out.GroupBy == "" {
		out.GroupBy = "project"
	}
	entries, err := s.Log(out.From, out.To, 0)
	if err != nil {
		return out, err
	}
	sums, labels, total := map[string]int64{}, map[string]string{}, int64(0)
	for _, e := range entries {
		day, _ := time.Parse(dayLayout, e.Day)
		key, label := "", ""
		switch out.GroupBy {
		case "project":
			key, label = fmt.Sprint(e.Project), e.Name // by ID: two projects may share a name
		case "day":
			key = e.Day
		case "week":
			key = monday(day).Format(dayLayout)
			label = key + " to " + monday(day).AddDate(0, 0, 6).Format(dayLayout)
		case "month":
			key = e.Day[:7]
		default:
			return out, errors.New("group_by must be project, day, week or month")
		}
		if label == "" {
			label = key
		}
		sums[key] += e.Seconds
		labels[key] = label
		total += e.Seconds
	}
	keys := make([]string, 0, len(sums))
	for k := range sums {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(a, b int) bool {
		if out.GroupBy == "project" && sums[keys[a]] != sums[keys[b]] {
			return sums[keys[a]] > sums[keys[b]]
		}
		return keys[a] < keys[b]
	})
	out.TotalHours, out.Groups = hours(total), []amount{}
	for _, k := range keys {
		out.Groups = append(out.Groups, amount{labels[k], hours(sums[k]), math.Round(float64(sums[k])/float64(total)*1000) / 10})
	}
	return out, nil
}

func aiProjects(s *Store, in listIn) (listOut, error) {
	out := listOut{Projects: []projectOut{}}
	from, to, _ := dayRange("", "")
	list, err := s.Projects(from, to)
	if err != nil {
		return out, err
	}
	for _, p := range list {
		if !contains(p.Name, in.NameContains) {
			continue
		}
		people, err := s.People(p.ID, from, to)
		if err != nil {
			return out, err
		}
		videos, err := stringsIn(s.db, `SELECT label FROM names WHERE project_id = ? AND ignored = 0 ORDER BY label COLLATE NOCASE`, p.ID)
		if err != nil {
			return out, err
		}
		out.Projects = append(out.Projects, projectOut{p.Name, hours(p.Seconds), p.Started, p.Last, people, videos})
	}
	return out, nil
}

func aiLog(s *Store, in logIn) (out logOut, err error) {
	if out.From, out.To, err = in.resolve(); err != nil {
		return out, err
	}
	entries, err := s.Log(out.From, out.To, 0)
	if err != nil {
		return out, err
	}
	out.Entries = []logLine{}
	for _, e := range entries {
		if contains(e.Name, in.Project) {
			out.Entries = append(out.Entries, logLine{e.Day, e.Name, hours(e.Seconds)})
		}
	}
	return out, nil
}

func addAI(mux *http.ServeMux, s *Store, key string) {
	auth := func(h http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			got := r.PathValue("key")
			if got == "" {
				got = r.URL.Query().Get("key")
			}
			if v, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer "); ok && got == "" {
				got = strings.TrimSpace(v)
			}
			if !same(got, key) {
				fail(w, http.StatusUnauthorized, "Missing or wrong Trimtime AI key.")
				return
			}
			w.Header().Set("Cache-Control", "no-store")
			h.ServeHTTP(w, r)
		})
	}

	srv := mcp.NewServer(&mcp.Implementation{Name: "trimtime", Title: "Trimtime", Version: "1"},
		&mcp.ServerOptions{Instructions: aiInstructions})
	closed := false
	tool := func(name, title, description string) *mcp.Tool {
		return &mcp.Tool{Name: name, Description: description, Annotations: &mcp.ToolAnnotations{
			Title: title, ReadOnlyHint: true, IdempotentHint: true, OpenWorldHint: &closed}}
	}
	mcp.AddTool(srv, tool("time_summary", "Time summary", "The team's total hours in a period, grouped by project, day, week or month."),
		func(_ context.Context, _ *mcp.CallToolRequest, in summaryIn) (*mcp.CallToolResult, summaryOut, error) {
			out, err := aiSummary(s, in)
			return nil, out, err
		})
	mcp.AddTool(srv, tool("list_projects", "List projects", "Every project: total hours, when it started, when it was last worked on, who worked on it (names only) and the videos grouped in it."),
		func(_ context.Context, _ *mcp.CallToolRequest, in listIn) (*mcp.CallToolResult, listOut, error) {
			out, err := aiProjects(s, in)
			return nil, out, err
		})
	mcp.AddTool(srv, tool("read_log", "Read the log", "The daily log: hours added to each project on each day, newest first."),
		func(_ context.Context, _ *mcp.CallToolRequest, in logIn) (*mcp.CallToolResult, logOut, error) {
			out, err := aiLog(s, in)
			return nil, out, err
		})
	h := auth(mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return srv },
		&mcp.StreamableHTTPOptions{Stateless: true, JSONResponse: true, DisableLocalhostProtection: true}))
	for _, m := range []string{"GET", "POST", "DELETE"} {
		mux.Handle(m+" /mcp", h)
		mux.Handle(m+" /mcp/{key}", h)
	}

	plain := func(path string, read func(r *http.Request) (any, error)) {
		mux.Handle("GET "+path, auth(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			v, err := read(r)
			if err != nil {
				fail(w, http.StatusBadRequest, err.Error())
				return
			}
			writeJSON(w, http.StatusOK, v)
		})))
	}
	period := func(r *http.Request) rangeIn {
		return rangeIn{r.URL.Query().Get("from"), r.URL.Query().Get("to")}
	}
	plain("/api/ai/summary", func(r *http.Request) (any, error) {
		return aiSummary(s, summaryIn{period(r), r.URL.Query().Get("group_by")})
	})
	plain("/api/ai/projects", func(r *http.Request) (any, error) {
		return aiProjects(s, listIn{r.URL.Query().Get("name_contains")})
	})
	plain("/api/ai/log", func(r *http.Request) (any, error) {
		return aiLog(s, logIn{period(r), r.URL.Query().Get("project")})
	})
}
