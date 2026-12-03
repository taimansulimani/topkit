#!/usr/bin/env ruby
# frozen_string_literal: true

# Lists App Store, site and README media that may be out of date.
#
# Reads media/manifest.yaml and, for each asset, reports:
#   - text gone: a string the asset shows is no longer in Topkit/ (as a Swift string
#     literal, or as the en-GB value of a Localizable.xcstrings key still used in Swift)
#   - source changed: files that draw the asset changed since the commit it was made from
#
# It is a note, not a gate: it always exits 0.
#
# Usage:
#   scripts/media-check.rb                 # check the working tree
#   scripts/media-check.rb --ref origin/main
#   scripts/media-check.rb --manifest path/to/manifest.yaml

require 'json'
require 'open3'
require 'optparse'
require 'yaml'

REPO_ROOT = File.expand_path('..', __dir__)
SOURCE_DIR = 'Topkit'
STRINGS_FILE = 'Topkit/Localizable.xcstrings'

options = { manifest: File.join(REPO_ROOT, 'media/manifest.yaml'), ref: nil }
OptionParser.new do |o|
  o.banner = 'Usage: scripts/media-check.rb [--ref REF] [--manifest FILE]'
  o.on('--ref REF', 'Check the code at REF instead of the working tree') { |v| options[:ref] = v }
  o.on('--manifest FILE', 'Manifest to read') { |v| options[:manifest] = v }
end.parse!

def git(*args)
  out, _err, status = Open3.capture3('git', '-C', REPO_ROOT, *args)
  [out, status.success?]
end

def note_and_exit(message)
  puts "Media check: #{message}"
  exit 0
end

begin
  manifest = YAML.safe_load(File.read(options[:manifest]))
rescue StandardError => e
  note_and_exit("could not read #{options[:manifest]}: #{e.message}")
end

ref = options[:ref]
if ref && !git('rev-parse', '--verify', '--quiet', "#{ref}^{commit}")[1]
  note_and_exit("#{ref} is not a commit in this clone")
end
head_label = ref || 'the working tree'

# Does `"text"` appear as a whole string literal anywhere under Topkit/?
def literal_in_source?(text, ref)
  needle = "\"#{text}\""
  args = ['grep', '-q', '-F', '-e', needle]
  args << ref if ref
  args += ['--', "#{SOURCE_DIR}/*.swift"]
  git(*args)[1]
end

def load_strings(ref)
  raw = if ref
          git('show', "#{ref}:#{STRINGS_FILE}")[0]
        else
          path = File.join(REPO_ROOT, STRINGS_FILE)
          File.exist?(path) ? File.read(path) : ''
        end
  JSON.parse(raw).fetch('strings', {})
rescue JSON::ParserError
  {}
end

# en-GB value => source keys, e.g. "Pick Colour" => ["Pick Color"].
def en_gb_keys(strings)
  map = Hash.new { |h, k| h[k] = [] }
  strings.each do |key, entry|
    unit = entry.dig('localizations', 'en-GB', 'stringUnit')
    map[unit['value']] << key if unit && unit['value']
  end
  map
end

strings_by_value = en_gb_keys(load_strings(ref))
literal_cache = {}
found = lambda do |text|
  literal_cache.fetch(text) do
    literal_cache[text] =
      literal_in_source?(text, ref) ||
      strings_by_value[text].any? { |key| literal_in_source?(key, ref) }
  end
end

findings = []
(manifest['assets'] || []).each do |asset|
  reasons = []

  missing = (asset['text'] || []).map(&:to_s).reject { |t| found.call(t) }
  unless missing.empty?
    reasons << "text gone: #{missing.map { |t| "\"#{t}\"" }.join(', ')} " \
               "(not in #{SOURCE_DIR}/ Swift strings or en-GB translations)"
  end

  base = asset['made_from'].to_s
  estimate = asset['made_from_is_estimate'] ? ' (made-from commit is an estimate)' : ''
  sources = (asset['sources'] || []).map { |g| ":(glob)#{g}" }
  if base.empty?
    reasons << 'no made_from commit in the manifest'
  elsif !git('rev-parse', '--verify', '--quiet', "#{base}^{commit}")[1]
    reasons << "can't compare sources: #{base} is not in this clone (shallow? fetch full history)"
  elsif !sources.empty?
    diff_args = ['diff', '--name-only', base]
    diff_args << ref if ref
    changed = git(*diff_args, '--', *sources)[0].split("\n")
    unless changed.empty?
      log_args = ['log', '--no-merges', '--format=%h %s', "#{base}..#{ref || 'HEAD'}", '--', *sources]
      commits = git(*log_args)[0].split("\n")
      lines = ["source changed since #{base}#{estimate}: #{changed.join(', ')}"]
      commits.first(8).each { |c| lines << "  #{c}" }
      lines << "  ... and #{commits.size - 8} more commits" if commits.size > 8
      lines << '  (uncommitted changes)' if commits.empty?
      reasons << lines.join("\n    ")
    end
  end

  next if reasons.empty?

  used = (asset['files'] || []).map { |f| f['used_in'] }.compact
  findings << [asset['id'], used, reasons]
end

total = (manifest['assets'] || []).size
if findings.empty?
  puts "Media check: all #{total} assets match #{head_label}."
  exit 0
end

puts "Media check: #{findings.size} of #{total} assets may be out of date against #{head_label}."
puts '(A note, not a failure. Text gone = something on screen was renamed or removed;'
puts ' source changed = look at the commits and decide. List: media/manifest.yaml)'
findings.each do |id, used, reasons|
  puts
  puts id
  puts "  used in: #{used.join('; ')}" unless used.empty?
  reasons.each { |r| puts "  - #{r}" }
end
exit 0
