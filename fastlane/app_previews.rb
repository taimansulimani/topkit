# App Preview upload for the `upload_app_previews` lane.
#
# Safety rules (TEC-374):
# - Target the version being released, never a hardcoded one.
# - Upload first; delete an old preview only after the uploads for its set succeeded
#   (processed by Apple, not just sent).
# - A video already live with the same checksum is kept, not re-uploaded.
# - App Store Connect allows 3 previews per set. When a set is full, the only way to
#   make room is to remove the old preview a new video replaces just before uploading
#   it. The plan marks those steps "make room" so a dry run shows them up front.
#
# The planner is pure (no network) and the runner talks to App Store Connect through a
# small adapter, so both can be exercised with fakes.

require "digest/md5"

module TopkitAppPreviews
  MAX_PER_SET = 3
  # macOS has a single App Preview display size.
  PREVIEW_TYPE = "DESKTOP".freeze
  EDITABLE_STATES = %w[
    PREPARE_FOR_SUBMISSION
    DEVELOPER_REJECTED
    REJECTED
    METADATA_REJECTED
    INVALID_BINARY
  ].freeze
  PROCESSING_TIMEOUT = 30 * 60
  POLL_INTERVAL = 15

  LocalVideo = Struct.new(:path, :name, :checksum, keyword_init: true)
  LivePreview = Struct.new(:id, :name, :checksum, keyword_init: true)
  # position: where the video sits in the local order (nil for removals).
  Step = Struct.new(:action, :video, :preview, :position, keyword_init: true) do
    def describe
      case action
      when :keep then "keep #{video.name} (already live, same file)"
      when :upload then "upload #{video.name}"
      when :make_room then "remove old #{preview.name} to make room (set is full), then upload #{video.name}"
      when :delete then "remove old #{preview.name}"
      end
    end
  end

  module_function

  # Reads MARKETING_VERSION from the Xcode project. Every target must agree.
  def marketing_version(pbxproj_path)
    versions = File.read(pbxproj_path).scan(/MARKETING_VERSION = "?([^";]+)"?;/).flatten.uniq
    raise "No MARKETING_VERSION in #{pbxproj_path}" if versions.empty?
    raise "Targets disagree on MARKETING_VERSION: #{versions.join(', ')}. Fix the project or pass version:" if versions.size > 1

    versions.first
  end

  # { "en-GB" => [LocalVideo, ...], ... } from <root>/<locale>/*.mp4, sorted by file name.
  def local_videos(root)
    Dir[File.join(root, "*")].select { |d| File.directory?(d) }.sort.each_with_object({}) do |dir, out|
      paths = Dir[File.join(dir, "*.mp4")].sort
      next if paths.empty?

      out[File.basename(dir)] = paths.map do |path|
        LocalVideo.new(path: path, name: File.basename(path), checksum: Digest::MD5.file(path).hexdigest)
      end
    end
  end

  # Ordered steps that turn `live` into `videos` for one preview set.
  def plan_set(live:, videos:, max: MAX_PER_SET)
    raise "#{videos.size} videos, App Store Connect allows #{max} per set" if videos.size > max

    unmatched = live.dup
    steps = []
    uploads = []

    videos.each_with_index do |video, position|
      match = unmatched.find { |p| p.checksum && p.checksum == video.checksum }
      if match
        unmatched.delete(match)
        steps << Step.new(action: :keep, video: video, preview: match, position: position)
      else
        uploads << [video, position]
      end
    end

    free = max - live.size
    uploads.each do |video, position|
      if free.positive?
        free -= 1
        steps << Step.new(action: :upload, video: video, position: position)
      else
        # Full set: replace the preview with the same file name if there is one.
        victim = unmatched.find { |p| p.name == video.name } || unmatched.first
        unmatched.delete(victim)
        steps << Step.new(action: :make_room, video: video, preview: victim, position: position)
      end
    end

    unmatched.each { |p| steps << Step.new(action: :delete, preview: p) }
    steps
  end

  def changes?(steps)
    steps.any? { |s| s.action != :keep }
  end

  # Executes one set's plan. `api` is a SpaceshipApi (or a fake with the same methods).
  # Raises on the first failure; nothing after the failing step runs.
  def run_set(api:, set_id:, steps:, log:)
    known_ids = api.preview_ids(set_id)
    final_ids = {} # position => preview id

    upload = lambda do |video|
      log.call("Uploading #{video.name}…")
      begin
        id = api.upload(set_id, video.path)
        known_ids << id
        api.wait_until_processed(id)
      rescue StandardError => e
        # Remove only the placeholder this run created; never an existing preview.
        (api.preview_ids(set_id) - known_ids).each { |stray| api.delete(stray) }
        api.delete(id) if id && api.preview_ids(set_id).include?(id)
        raise "Upload of #{video.name} failed: #{e.message}"
      end
      log.call("#{video.name} processed by Apple.")
      id
    end

    steps.each do |step|
      case step.action
      when :keep
        final_ids[step.position] = step.preview.id
      when :upload
        final_ids[step.position] = upload.call(step.video)
      when :make_room
        log.call("Set is full: removing old #{step.preview.name} to make room for #{step.video.name}.")
        api.delete(step.preview.id)
        known_ids.delete(step.preview.id)
        begin
          final_ids[step.position] = upload.call(step.video)
        rescue StandardError => e
          raise "#{e.message}. Old #{step.preview.name} was already removed to make room; this set now has one preview fewer. Fix and run again."
        end
      when :delete
        log.call("Removing old #{step.preview.name}.")
        api.delete(step.preview.id)
      end
    end

    order = final_ids.sort.map(&:last)
    api.reorder(set_id, order) unless api.preview_ids(set_id) == order
  end

  # Thin adapter over fastlane's Spaceship::ConnectAPI.
  class SpaceshipApi
    def preview_ids(set_id)
      previews(set_id).map(&:id)
    end

    def previews(set_id)
      set = Spaceship::ConnectAPI::AppPreviewSet.get(app_preview_set_id: set_id, includes: "appPreviews")
      Array(set.app_previews)
    end

    def upload(set_id, path)
      Spaceship::ConnectAPI::AppPreview.create(app_preview_set_id: set_id, path: path, wait_for_processing: false).id
    end

    def wait_until_processed(preview_id)
      deadline = Time.now + PROCESSING_TIMEOUT
      loop do
        preview = Spaceship::ConnectAPI::AppPreview.get(app_preview_id: preview_id)
        state = (preview.asset_delivery_state || {})
        case state["state"]
        when "COMPLETE" then return
        when "FAILED" then raise "Apple could not process it: #{Array(state['errors']).map { |e| e['description'] || e['code'] }.join('; ')}"
        end
        raise "still processing after #{PROCESSING_TIMEOUT / 60} minutes" if Time.now > deadline

        sleep(POLL_INTERVAL)
      end
    end

    def delete(preview_id)
      Spaceship::ConnectAPI.delete_app_preview(app_preview_id: preview_id)
    end

    def reorder(set_id, ids)
      Spaceship::ConnectAPI.patch_app_preview_set_previews(app_preview_set_id: set_id, app_preview_ids: ids)
    end
  end
end
