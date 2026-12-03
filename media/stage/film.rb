#!/usr/bin/env ruby
# frozen_string_literal: true

# Films one scene in the demo VM: media/stage/film.rb media/scenes/ID.yaml OUT_RAW_DIR
#
# The whole scene is one take: `take` (media/stage/take.swift) records the VM's
# screen and pointer and plays the steps on the same clock, marking where each
# shot's steps begin, so the edit cuts exactly there (raw/timing.json).
#
# A shot's `setup` runs before its mark and is cut out of the video, its parts
# in the order written:
#   front: orbit                 bring the app forward
#   window: [x, y, w, h]         place its window (default: as `ready` left it)
#   region: [x, y, w, h]         start a screenshot and drag this region
#   steps: [...]                 anything else
# Opening a new region first closes any capture Topkit still has open.
#
# Steps:
#   key: ctrl+shift+s            wait: 0.5             type: some text
#   front: slate                 bring another app forward (as in setup)
#   move: T | {to: T, dur, dx, dy}  click: T | null (where the pointer is)
#   right_click: T
#   drag: {from: T, to: T, dur, lead}  lead: time to reach `from` (0: already there)
#   hover: {to: T, dur, hold}    at: 7.25  wait until 7.25 s after the shot's mark
#                                (exact timing against 1.0, whatever the steps cost)
#   trace: {points: [[x, y, t]...], press: true}   follow a path recorded from
#                                Tommy's footage at its own pace (pressed: draws)
#   scroll: {at: T, lines: -10, dur}
#   brush_colour: [r, g, b]      Topkit's drawing colour (0-1) for the next capture or
#                                Annotate session; `default` for red (every take starts red)
#   halo_colour: [r, g, b]       Halo's ring colour (and the Clicks ring); `default` for white
#   hold: shift / release: shift a modifier held down across the steps between
#   defaults: {key: value}       Topkit Dev settings (bool, number or string)
# T is a point [x, y] in screen points (1470 x 956, top left), a name from the
# scene's `targets:`, or a control's own name (toolbar.Pen, recordbar.Clicks,
# player.Delete, menu."Green Check", menubar.Topkit) that `take` finds on screen.
# Moves without `dur` take 0.45-0.85 s by distance, the pace measured from
# Tommy's footage (media/STYLE.md).

require "fileutils"
require "shellwords"
require "json"
require "yaml"
require_relative "stage"

PRE_CLICK = 0.12
CLICK_HOLD = 0.08
POST_CLICK = 0.25

class Plan
  attr_reader :ops

  def initialize(targets, app_name = ->(id) { id.to_s.capitalize })
    @targets = targets || {}
    @app_name = app_name
    @ops = []
  end

  # A point, or the name of a control for `take` to find.
  def at(t)
    return { x: t[0].to_f, y: t[1].to_f } if t.is_a?(Array)

    pt = @targets[t.to_s]
    pt ? { x: pt[0].to_f, y: pt[1].to_f } : { target: t.to_s }
  end

  def move(to, dur = nil, dx: nil, dy: nil)
    op = { op: "move" }.merge(at(to))
    op[:dur] = dur.to_f if dur
    op[:dx] = dx.to_f if dx
    op[:dy] = dy.to_f if dy
    @ops << op
  end

  def wait(s)
    @ops << { op: "wait", s: s.to_f }
  end

  def click(t, right: false)
    unless t.nil?
      move(t)
      wait(PRE_CLICK)
    end
    @ops << { op: right ? "rdown" : "down" }
    wait(CLICK_HOLD)
    @ops << { op: right ? "rup" : "up" }
    wait(POST_CLICK)
  end

  def colour_defaults(key, v)
    comps = %w[Red Green Blue Alpha]
    if v == "default"
      comps.map { |c| "defaults delete com.topkit.app.dev #{key}#{c} 2>/dev/null" }.join("; ") + "; true"
    else
      comps.zip(v + [1]).map { |c, x| "defaults write com.topkit.app.dev #{key}#{c} -float #{x}" }.join("; ")
    end
  end

  def step(s)
    k, v = s.first
    case k
    when "key" then @ops << { op: "key", combo: v }
    when "front" then setup(@app_name, { "front" => v }) # bring another app forward mid-setup
    when "wait" then wait(v)
    when "at" then @ops << { op: "until", s: v.to_f } # seconds after the shot's mark, for scenes timed to 1.0
    when "type" then @ops << { op: "type", text: v }
    when "move" then v.is_a?(Hash) ? move(v.fetch("to"), v["dur"], dx: v["dx"], dy: v["dy"]) : move(v)
    when "click" then click(v) # null: where the pointer is
    when "right_click" then click(v, right: true)
    when "drag" # lead: seconds to reach `from` (0 when the pointer is already there)
      move(v.fetch("from"), v["lead"])
      wait(PRE_CLICK)
      @ops << { op: "down" }
      wait(0.1)
      move(v.fetch("to"), v.fetch("dur", 0.7))
      wait(0.1)
      @ops << { op: "up" }
      wait(0.2)
    when "trace" # a recorded path, at its own pace; press: true draws it
      pts = v.fetch("points")
      move(pts[0][0..1], v["dur"])
      if v["press"]
        wait(PRE_CLICK)
        @ops << { op: "down" }
        wait(0.1)
      end
      @ops << { op: "trace", points: pts.map { |a| a.map(&:to_f) } }
      if v["press"]
        wait(0.1)
        @ops << { op: "up" }
        wait(0.2)
      end
    when "hover"
      move(v.fetch("to"), v["dur"])
      wait(v.fetch("hold", 0.6))
    when "brush_colour" # Topkit's drawing colour for the next capture or Annotate session; default: red
      @ops << { op: "shell", text: colour_defaults("brushColor", v) }
    when "halo_colour" # Halo's ring colour (also the Clicks ring); default: white
      @ops << { op: "shell", text: colour_defaults("haloColor", v) }
    when "defaults" # Topkit Dev settings, e.g. {launchOnLogin: true, brushColorMode: mono}
      @ops << { op: "shell", text: v.map { |k, x|
        type = x == true || x == false ? "-bool" : x.is_a?(Numeric) ? "-float" : "-string"
        "defaults write com.topkit.app.dev #{k} #{type} #{Shellwords.escape(x.to_s)}"
      }.join("; ") }
    when "hold" then @ops << { op: "hold", combo: v } # a modifier held for the next steps (shift, cmd...)
    when "release" then @ops << { op: "release", combo: v }
    when "scroll"
      move(v.fetch("at")) if v["at"]
      @ops << { op: "scroll", lines: v.fetch("lines"), dur: v.fetch("dur", 1.0) }
    else abort("unknown step #{k}")
    end
  end

  # Setup parts run in the order they are written.
  def setup(app_name, s)
    return unless s

    s.each do |k, v|
      case k
      when "front"
        @ops << { op: "press", target: "Close" } # a capture still open sits over everything
        wait(0.3)
        @ops << { op: "front", app: app_name.call(v) }
        wait(0.8)
      when "window"
        @ops << { op: "window", app: app_name.call(s["front"]), x: v[0], y: v[1], w: v[2], h: v[3] }
        wait(0.3)
      when "region"
        @ops << { op: "press", target: "Close" }
        wait(0.3)
        @ops << { op: "key", combo: "ctrl+shift+s" }
        wait(0.6)
        step("drag" => { "from" => [v[0], v[1]], "to" => [v[0] + v[2], v[1] + v[3]], "dur" => 0.5 })
        wait(0.6)
      when /\Asteps\d*\z/ then v.each { |x| step(x) } # steps, steps2...: more steps later in the order
      else abort("unknown setup #{k}")
      end
    end
  end

  def mark(name)
    @ops << { op: "mark", name: name }
  end
end

def plan_for(scene, stage)
  pl = Plan.new(scene["targets"])
  scene.fetch("shots").each do |shot|
    pl.setup(stage.method(:app_name), shot["setup"])
    pl.mark(shot.fetch("name"))
    shot.fetch("steps").each { |s| pl.step(s) }
  end
  pl.ops
end

# Working out a scene: play some shots (setup and steps, no recording) and
# screenshot the VM after each one.
#   film.rb SCENE --try SHOT... [--ready] [--no-setup]
def try_shots(scene, stage, names, setup: true)
  out = File.join(Stage::BUILD, "try")
  FileUtils.mkdir_p(out)
  scene.fetch("shots").select { |s| names.include?(s["name"]) }.each do |shot|
    pl = Plan.new(scene["targets"])
    pl.setup(stage.method(:app_name), shot["setup"]) if setup
    shot.fetch("steps").each { |s| pl.step(s) }
    stage.play(pl.ops)
    png = File.join(out, "#{shot['name']}.png")
    stage.shot(png)
    puts png
  end
end

# A stills scene (`stills:` instead of `shots:`): play each still's steps, then
# capture Topkit Dev's window whose title matches `window` (with its shadow, as
# screencapture -l takes it) to OUT_DIR/NAME.png.
#   film.rb SCENE OUT_DIR    (for a scene with stills)
def film_stills(scene, stage, out)
  FileUtils.mkdir_p(out)
  scene.fetch("stills").map do |still|
    pl = Plan.new(scene["targets"])
    still.fetch("steps", []).each { |s| pl.step(s) }
    stage.play(pl.ops)
    g = "/tmp/still-#{still.fetch('name')}.png"
    title = still.fetch("window")
    stage.exec("id=$(#{Stage::TAKE} windows | awk -v t=#{Shellwords.escape(title)} " \
               "'$1==\"Topkit\" && $2==\"Dev\" && $5==\"0\" && index($0, t) {gsub(\"#\",\"\",$3); print $3; exit}'); " \
               "[ -n \"$id\" ] || { echo 'no window #{title}' >&2; exit 1; }; screencapture -x -l $id #{g}")
    stage.pull([g], out).first.tap { |f| FileUtils.mv(f, File.join(out, "#{still['name']}.png")) }
    File.join(out, "#{still['name']}.png").tap { |f| puts f }
  end
end

def ready_args(scene)
  st = scene["stage"] || {}
  [st["apps"] || [], { wallpaper: st["wallpaper"], menu_bar: st.fetch("menu_bar", true), defaults: st["defaults"] || {} }]
end

if $PROGRAM_NAME == __FILE__
  scene_file = ARGV.shift
  scene = YAML.safe_load(File.read(scene_file))
  stage = Stage.new
  stage.ensure_up
  if ARGV.delete("--try")
    stage.install_take
    stage.ready(ready_args(scene)[0], **ready_args(scene)[1]) if ARGV.delete("--ready")
    setup = !ARGV.delete("--no-setup")
    try_shots(scene, stage, ARGV, setup: setup)
    exit
  end
  raw = ARGV.shift
  abort("usage: film.rb media/scenes/ID.yaml OUT_RAW_DIR | --try SHOT...") unless raw
  stage.ready(ready_args(scene)[0], **ready_args(scene)[1])
  if scene["stills"]
    stage.install_take
    film_stills(scene, stage, raw)
    exit
  end
  name = File.basename(scene_file, ".yaml")
  files = stage.record(plan_for(scene, stage), name, raw)
  video = File.join(raw, "capture.mp4")
  FileUtils.mv(files[0], video)
  FileUtils.mv(files[1], File.join(raw, "capture.pointer.json"))
  t = JSON.parse(File.read(files[2]))
  FileUtils.rm_f(files[2])
  unless (prompts = t.fetch("capture_prompts", [])).empty?
    marks = t["shots"].sort_by { |_, v| v }
    at = prompts.map { |p| "#{format('%.1f', p)} s (#{(marks.select { |_, v| v <= p }.last || ['setup'])[0]})" }
    abort("macOS asked about screen capture mid-take at #{at.join(', ')}: Allow was pressed, film again")
  end
  shots = scene["shots"].map { |s| s["name"] }
  missing = shots - t["shots"].keys
  abort("shots never marked: #{missing.join(', ')}") unless missing.empty?
  File.write(File.join(raw, "timing.json"),
             JSON.pretty_generate({ "video" => "capture.mp4", "pointer" => "capture.pointer.json",
                                    "shots" => shots.to_h { |s| [s, t["shots"][s]] } }) + "\n")
  puts "  -> #{video} (#{shots.size} shots)"
end
