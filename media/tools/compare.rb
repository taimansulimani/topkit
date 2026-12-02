#!/usr/bin/env ruby
# frozen_string_literal: true

# Side-by-side sheet of an old and a new video (or image) at the same timestamps:
# old on the left, new on the right, one row per timestamp.
#
#   media/tools/compare.rb OLD NEW SHEET.png [--every 1.5] [--width 720]
#   media/tools/compare.rb OLD.png NEW.png SHEET.png

require "fileutils"
require "optparse"
require "tmpdir"

opts = { every: 1.5, width: 720 }
OptionParser.new do |o|
  o.on("--every S", Float) { |v| opts[:every] = v }
  o.on("--width W", Integer) { |v| opts[:width] = v }
end.parse!
old, new, sheet = ARGV
abort("usage: compare.rb OLD NEW SHEET.png [--every S] [--width W]") unless sheet

def duration(f)
  `ffprobe -v error -show_entries format=duration -of csv=p=0 "#{f}"`.to_f
end

def grab(src, t, w, out)
  args = ["ffmpeg", "-v", "error", "-y"]
  args += ["-ss", format("%.3f", t)] if t
  args += ["-i", src, "-frames:v", "1", "-vf", "scale=#{w}:-2:flags=lanczos", "-update", "1", out]
  system(*args) || abort("ffmpeg failed on #{src}")
end

image = ->(f) { f =~ /\.(png|jpe?g)\z/i }
Dir.mktmpdir("compare") do |dir|
  rows = []
  times = if image.(old) && image.(new)
            [nil]
          else
            len = [duration(old), duration(new)].min
            (0..((len - 0.05) / opts[:every]).floor).map { |i| (i * opts[:every]).round(2) }
          end
  times.each_with_index do |t, i|
    a = File.join(dir, "a#{i}.png")
    b = File.join(dir, "b#{i}.png")
    grab(old, t, opts[:width], a)
    grab(new, t, opts[:width], b)
    row = File.join(dir, format("r%03d.png", i))
    label = t ? format("%.2f s", t) : ""
    system("magick", a, b, "-background", "#222", "-splice", "8x0", "+append", "-chop", "8x0",
           "-gravity", "northwest", "-background", "#222", "-splice", "0x28",
           "-fill", "#ddd", "-font", "/System/Library/Fonts/SFNS.ttf", "-pointsize", "18",
           "-annotate", "+6+4", "#{label}   old (left)  |  new (right)", row) || abort("magick failed")
    rows << row
  end
  FileUtils.mkdir_p(File.dirname(File.expand_path(sheet)))
  system("magick", *rows, "-background", "#222", "-append", sheet) || abort("magick failed")
end
puts sheet
