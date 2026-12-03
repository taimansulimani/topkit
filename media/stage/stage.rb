#!/usr/bin/env ruby
# frozen_string_literal: true

# The demo VM ("topkit-stage", a Tart clone of macos-tahoe-base), run headless:
# no window ever opens on the host. Commands go in over the Tart guest agent
# (`tart exec`), files through a shared folder (media/.build/share, seen in the
# VM as /Volumes/My Shared Files/share). Input and recording happen inside the
# VM (`take`, media/stage/take.swift).
#
#   media/stage/stage.rb up | down | status
#   media/stage/stage.rb prepare          # build Topkit Dev, install and set up the stage, reboot
#   media/stage/stage.rb ready APP...     # before a take: apps open and filling the screen,
#                                         # Topkit Dev running, clipboard seeded, clock 16 Aug 09:31
#   media/stage/stage.rb shot OUT.png     # what the VM's screen shows now
#   media/stage/stage.rb play PLAN.json   # play steps (take ops) without recording
#   media/stage/stage.rb exec CMD...

require "fileutils"
require "json"
require "open3"
require "shellwords"
require "time"

class Stage
  VM = "topkit-stage"
  MEDIA = File.expand_path("..", __dir__)
  REPO = File.expand_path("..", MEDIA)
  BUILD = File.join(MEDIA, ".build")
  SHARE = File.join(BUILD, "share")
  GUEST_SHARE = "/Volumes/My Shared Files/share"
  GUEST_HOME = "/Users/admin"
  TAKE = "#{GUEST_HOME}/bin/take"
  LOG = File.join(BUILD, "vm.log")
  DEV_APP = File.join(BUILD, "dd/Build/Products/Debug/Topkit Dev.app")
  # The clock in Tommy's 1.0 screenshots.
  CLOCK = "0816093126" # mmddHHMMyy: 16 Aug 2026 09:31

  def tart(*args, quiet: false)
    out, err, st = Open3.capture3("tart", *args)
    raise "tart #{args.first} failed: #{err.strip} #{out.strip}" unless st.success? || quiet

    out
  end

  def running?
    JSON.parse(tart("list", "--format", "json")).any? { |v| v["Name"] == VM && v["State"] == "running" }
  end

  def exec(cmd, quiet: false)
    tart("exec", VM, "/bin/zsh", "-lc", cmd, quiet: quiet)
  end

  def agent?
    Open3.capture3("tart", "exec", VM, "true")[2].success?
  end

  def ensure_up
    FileUtils.mkdir_p(SHARE)
    unless running?
      # Its own session, so the VM outlives the shell that started it.
      pid = fork do
        Process.setsid
        Kernel.exec("tart", "run", VM, "--no-graphics", "--no-audio", "--dir", "share:#{SHARE}",
                    out: LOG, err: LOG, in: File::NULL)
      end
      Process.detach(pid)
    end
    180.times do
      return if agent?

      sleep 2
    end
    raise "VM guest agent never answered (see #{LOG})"
  end

  def down
    tart("stop", VM) if running?
  end

  def reboot
    exec("sudo shutdown -r now", quiet: true)
    60.times do
      break unless agent?

      sleep 1
    end
    ensure_up
    sleep 8 # let the login session settle
  end

  # Files replaced in place on the host go stale inside the VM's view of the
  # shared folder, so every push goes to a folder of its own. Returns its path
  # in the VM.
  def push(files)
    name = "in-#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{rand(1000)}"
    dir = File.join(SHARE, name)
    files.each do |dest, src|
      d = File.join(dir, dest)
      FileUtils.mkdir_p(File.dirname(d))
      system("ditto", src, d, exception: true)
    end
    "#{GUEST_SHARE}/#{name}"
  end

  # Copies guest files out through a fresh folder in the share; returns host paths.
  def pull(guest_paths, to)
    name = "out-#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{rand(1000)}"
    g = "#{GUEST_SHARE}/#{name}"
    exec("mkdir -p #{Shellwords.escape(g)} && cp #{guest_paths.map { |p| Shellwords.escape(p) }.join(' ')} #{Shellwords.escape(g)}/")
    FileUtils.mkdir_p(to)
    guest_paths.map do |p|
      dest = File.join(to, File.basename(p))
      FileUtils.mv(File.join(SHARE, name, File.basename(p)), dest)
      dest
    end.tap { FileUtils.rm_rf(File.join(SHARE, name)) }
  end

  def swift_tool(name)
    bin = File.join(BUILD, name)
    src = File.join(__dir__, "#{name}.swift")
    if !File.exist?(bin) || File.mtime(bin) < File.mtime(src)
      system("swiftc", "-O", "-target", "arm64-apple-macos14", "-o", bin, src, exception: true)
    end
    bin
  end

  def build_topkit
    puts "building Topkit Dev"
    system("xcodebuild", "-project", File.join(REPO, "Topkit.xcodeproj"), "-scheme", "Topkit",
           "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64",
           "-derivedDataPath", File.join(BUILD, "dd"), "build", "-quiet", exception: true)
  end

  # The app's code requirement, compiled, as hex: what TCC stores for a grant.
  def csreq_hex(app)
    out, = Open3.capture2e("codesign", "-d", "-r-", app)
    req = out[/^designated => (.*)$/, 1] or raise "no designated requirement for #{app}"
    bin, st = Open3.capture2("csreq", "-r-", "-b", "/dev/stdout", stdin_data: req, binmode: true)
    raise "csreq failed" unless st.success?

    bin.unpack1("H*")
  end

  def prepare
    ensure_up
    build_topkit
    hex = File.join(BUILD, "topkit-dev.csreq.hex")
    File.write(hex, csreq_hex(DEV_APP))
    black = File.join(BUILD, "black.png")
    system("magick", "-size", "2940x1912", "xc:black", black, exception: true) unless File.exist?(black)
    files = {
      "apps/Topkit Dev.app" => DEV_APP, "apps/Topkit Dev.app.csreq.hex" => hex,
      "bin/take" => swift_tool("take"), "bin/display" => swift_tool("display"),
      "demo-apps" => File.expand_path("~/Projects/demo-apps"), "black.png" => black,
      "seed-clipboard.sh" => File.join(REPO, "scripts/seed-clipboard.sh"),
      "seed-assets" => File.join(REPO, "scripts/seed-assets"),
      "guest-setup.sh" => File.join(__dir__, "guest-setup.sh"),
      "capture-approvals.py" => File.join(__dir__, "capture-approvals.py"),
    }
    Dir[File.expand_path("~/Applications/*.app")].each do |a|
      plist = File.join(a, "Contents/Info.plist")
      next unless File.exist?(plist) && File.read(plist, mode: "rb").include?("127.0.0.1:8935")

      files["webapps/#{File.basename(a)}"] = a
    end
    dir = push(files)
    puts exec("#{Shellwords.escape(dir)}/bin/display set 1470 956")
    puts exec("zsh #{Shellwords.escape(dir)}/guest-setup.sh #{Shellwords.escape(dir)} 2>&1 | grep -v '### Error'")
    FileUtils.rm_rf(File.join(SHARE, File.basename(dir)))
    puts "rebooting"
    reboot
    puts exec("defaults read -g AppleInterfaceStyle; defaults read -g AppleLocale; #{TAKE} wallpaper #{GUEST_HOME}/Pictures/black.png")
    install_take
    make_webapps
    grant_save_folder
  end

  # Topkit asks once, on the first recording, for the folder recordings go to
  # (Desktop, as in Tommy's 1.0 videos); its sandbox bookmark then lives in
  # Topkit Dev's settings.
  def grant_save_folder
    exec("open -a 'Topkit Dev'; sleep 3")
    play([{ op: "key", combo: "ctrl+shift+r" }, { op: "wait", s: 1.5 }, { op: "press", target: "Grant Access" },
          { op: "wait", s: 1.0 }, { op: "key", combo: "escape" }, { op: "wait", s: 0.5 }])
    puts exec("defaults read com.topkit.app.dev recordingSaveFolder")
  end

  # Safari web apps are registered by Safari on the Mac that makes them, so they
  # are made here the way Tommy made his: Safari, File > Add to Dock.
  def make_webapps
    pages = Dir[File.expand_path("~/Projects/demo-apps/*.html")].map { |f| File.basename(f) }.sort
    exec("rm -rf ~/Applications/*.app(N)")
    pages.each do |page|
      exec("open -a Safari http://127.0.0.1:8935/#{page}; sleep 4")
      play([{ op: "move", target: "File", dur: 0.2 }, { op: "down" }, { op: "up" }, { op: "wait", s: 0.6 },
            { op: "move", target: "Add to Dock…", dur: 0.2 }, { op: "down" }, { op: "up" }, { op: "wait", s: 1.5 },
            { op: "key", combo: "return" }, { op: "wait", s: 3 }])
      exec("osascript -e 'quit app \"Safari\"' 2>/dev/null; pkill -x Safari; sleep 1", quiet: true)
      exec("for a in ~/Applications/*.app(N); do pkill -f \"$a\" ; done; true", quiet: true)
    end
    puts exec("ls ~/Applications")
  end

  def play(ops)
    plan = File.join(BUILD, "plan.json")
    File.write(plan, JSON.generate(ops))
    dir = push("plan.json" => plan)
    exec("#{TAKE} play #{Shellwords.escape(dir)}/plan.json")
    FileUtils.rm_rf(File.join(SHARE, File.basename(dir)))
  end

  # Records the plan in one take; returns the raw files on the host.
  def record(ops, name, raw_dir)
    plan = File.join(BUILD, "plan.json")
    File.write(plan, JSON.generate(ops))
    dir = push("plan.json" => plan)
    rec = "#{GUEST_HOME}/rec"
    puts exec("mkdir -p #{rec} && #{TAKE} record #{Shellwords.escape(dir)}/plan.json #{rec} #{Shellwords.escape(name)}")
    FileUtils.rm_rf(File.join(SHARE, File.basename(dir)))
    pull(%w[mp4 pointer.json timing.json].map { |e| "#{rec}/#{name}.#{e}" }, raw_dir)
  end

  def shot(png)
    g = "/tmp/shot.png"
    exec("screencapture -x #{g}")
    out = pull([g], File.dirname(File.expand_path(png)))
    FileUtils.mv(out[0], png) unless File.expand_path(out[0]) == File.expand_path(png)
    png
  end

  def app_name(id)
    id.to_s.capitalize
  end

  # Before a take: the scene's apps open and filling the screen, Topkit Dev
  # running with a seeded clipboard, the clock at 16 Aug 09:31.
  def install_take
    dir = push("take" => swift_tool("take"))
    exec("cp #{Shellwords.escape(dir)}/take #{TAKE}")
    FileUtils.rm_rf(File.join(SHARE, File.basename(dir)))
  end

  # A scene's `stage:` can set `wallpaper:` (an image, or a video whose last frame
  # is used, ~ allowed) and `menu_bar: false` (auto-hidden, for full-screen shots
  # like the site hero), and `defaults:` (Topkit Dev settings written before it
  # launches, e.g. launchOnLogin, which it applies at launch). Every other take
  # gets the black desktop and the menu bar.
  def ready(apps, wallpaper: nil, menu_bar: true, defaults: {})
    install_take
    picture = "#{GUEST_HOME}/Pictures/black.png"
    if wallpaper
      src = File.expand_path(wallpaper)
      img = File.join(BUILD, "wallpaper.png")
      if src =~ /\.(mp4|mov)\z/i
        system("ffmpeg", "-v", "error", "-y", "-sseof", "-0.1", "-i", src, "-update", "1", "-frames:v", "1",
               "-vf", "scale=2940:1912:flags=lanczos", img, exception: true)
      else
        system("magick", src, "-resize", "2940x1912!", img, exception: true)
      end
      dir = push("wallpaper.png" => img)
      exec("cp #{Shellwords.escape(dir)}/wallpaper.png #{GUEST_HOME}/Pictures/scene.png")
      FileUtils.rm_rf(File.join(SHARE, File.basename(dir)))
      picture = "#{GUEST_HOME}/Pictures/scene.png"
    end
    exec("#{TAKE} wallpaper #{picture}", quiet: true)
    # Apps read the auto-hide setting when they launch: every app but Finder is
    # (re)launched for the take, so restart Finder when it changes.
    hide = menu_bar ? 0 : 1
    exec("[ \"$(defaults read -g _HIHideMenuBar 2>/dev/null || echo 0)\" = #{hide} ] || " \
         "{ defaults write -g _HIHideMenuBar -bool #{!menu_bar}; killall Finder; sleep 2; }; true", quiet: true)
    # Fresh pages every take: quit the web apps.
    exec("for a in ~/Applications/*.app(N); do pkill -f \"$a\"; done; true", quiet: true)
    exec("sudo sntp -sS time.apple.com >/dev/null 2>&1 || true", quiet: true) # real time while pages load
    # The record shot turns Clicks on and the draw shot sets a colour: start every
    # take with Clicks off, the default red and white halo, mic off, and an empty clipboard history
    # (seeded below), so every take shows the same items.
    settings = defaults.map do |k, x|
      type = x == true || x == false ? "-bool" : x.is_a?(Numeric) ? "-float" : "-string"
      "defaults write com.topkit.app.dev #{k} #{type} #{Shellwords.escape(x.to_s)}; "
    end.join
    exec("pkill -x 'Topkit Dev'; sleep 1; defaults write com.topkit.app.dev recordingShowClicks -bool false; " \
         "defaults delete com.topkit.app.dev clipboardHistory 2>/dev/null; " \
         "rm -f ~/Library/Application\\ Support/Topkit/clipboard_images/*.png(N); " \
         "defaults write com.topkit.app.dev recordingDictationSubtitles -bool false; " \
         "defaults write com.topkit.app.dev launchOnLogin -bool false; " \
         "for c in Red Green Blue Alpha; do defaults delete com.topkit.app.dev brushColor$c 2>/dev/null; defaults delete com.topkit.app.dev haloColor$c 2>/dev/null; done; " \
         "#{settings}open --stdout /tmp/topkit.log --stderr /tmp/topkit.log -a 'Topkit Dev'", quiet: true)
    ops = []
    apps.each do |a|
      ops << { op: "front", app: app_name(a) } << { op: "wait", s: 2.5 } << { op: "window", app: app_name(a) }
    end
    play(ops)
    exec("cd #{GUEST_HOME}/seed && bash seed-clipboard.sh")
    exec("sudo date #{CLOCK} >/dev/null")
    # replayd re-asks about screen capture once an approval is due, mid-take:
    # mark it approved again. replayd keeps the file in memory and writes it back
    # when it quits, so stop it hard first (no write-back); it restarts on demand
    # and reads the new file.
    dir = push("capture-approvals.py" => File.join(__dir__, "capture-approvals.py"))
    approvals = "#{GUEST_HOME}/Library/Group\\ Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
    exec("killall -9 replayd 2>/dev/null; /usr/bin/python3 #{Shellwords.escape(dir)}/capture-approvals.py #{approvals}; " \
         "killall -9 replayd 2>/dev/null; true")
    puts exec("sleep 1; #{TAKE} allow") # any prompt already up
    FileUtils.rm_rf(File.join(SHARE, File.basename(dir)))
  end
end

if $PROGRAM_NAME == __FILE__
  s = Stage.new
  case ARGV.shift
  when "up" then s.ensure_up; puts("up")
  when "down" then s.down
  when "status" then puts(s.running? ? "running" : "stopped")
  when "prepare" then s.prepare
  when "webapps" then s.ensure_up; s.install_take; s.make_webapps
  when "ready" then s.ensure_up; s.ready(ARGV)
  when "shot" then puts s.shot(ARGV.fetch(0))
  when "play" then s.play(JSON.parse(File.read(ARGV.fetch(0))))
  when "exec" then puts s.exec(ARGV.join(" "))
  when "ax" then s.install_take; puts s.exec("#{Stage::TAKE} ax #{ARGV.map { |a| Shellwords.escape(a) }.join(' ')}")
  else abort("usage: stage.rb up|down|status|prepare|ready APP...|shot OUT.png|play PLAN.json|exec CMD")
  end
end
