/// Where each Lume setting syncs (spec section 3). `.tv` stands for "this kind of device" (`GFSettingsSync` maps it
/// to `tv` or `ios`). A Lume setting missing here stays on the device; `ci/settings-tripwire.sh` stops the tests when
/// a Lume release adds one.
enum GFSettingsCatalog {
    static let keys: [String: GFSettingsGroup] = {
        var map: [String: GFSettingsGroup] = [:]
        for key in everywhere { map[key] = .all }
        for key in perKind { map[key] = .tv }
        for key in deviceOnly { map[key] = .device }
        return map
    }()

    static func group(for key: String) -> GFSettingsGroup? {
        keys[key]
    }

    static let everywhere: [String] = [
        PlayerSettings.Language.preferredAudioLanguagesKey, PlayerSettings.Playback.autoPlayNextKey,
        PlayerSettings.Playback.showNextEpisodeButtonKey, PlayerSettings.Playback.showSkipIntroButtonKey,
        SortStorageKey.liveCategories, SortStorageKey.liveContent, SortStorageKey.movieCategories,
        SortStorageKey.movieContent, SortStorageKey.seriesCategories, SortStorageKey.seriesContent,
        SyncFrequency.storageKey, SyncFrequency.epgStorageKey, GuideSettings.followServerKey, GFChannelNames.settingKey,
        SportsSyncService.tabEnabledKey, SportsSyncService.hideScoresKey, RecommendationSettings.enabledKey,
        RecommendationSettings.manualRecalculationKey, SearchSettings.searchAllPlaylistsKey,
        // Lume 2.8.0
        PlayerSettings.Playback.chooseSourceBeforePlayingKey, PlayerSettings.Playback.liveQualitySwitchKey,
        // Lume 3.2: one card per title across playlists
        LibrarySettings.groupDuplicateTitlesKey,
        // Lume GF: the shows followed (GFFollowStore)
        GFFollowedShows.storageKey,
        // Lume 3.5: subtitles turned on in the preferred subtitle languages, one switch for every engine (it replaced
        // KSPlayer's own), and those languages, like the preferred audio languages
        PlayerSettings.Language.autoSelectSubtitlesKey, PlayerSettings.Language.preferredSubtitleLanguagesKey
    ]

    static let perKind: [String] = [
        AppAppearance.storageKey, HomeLayoutSettings.sectionOrderKey, HomeLayoutSettings.disabledSectionsKey,
        HomeLayoutSettings.enabledSectionsKey, HomeLayoutSettings.recentlyWatchedIncludesLiveTVKey,
        PlayerSettings.Playback.rotateToLandscapeKey, SubtitleStyle.storageKey,
        TopShelfSettings.enabledKey, TopShelfSettings.styleKey, TopShelfSettings.sectionOrderKey,
        TopShelfSettings.disabledSectionsKey, TopShelfSettings.itemsPerSectionKey,
        LiveTVLayoutMode.storageKey, PlayerSettings.engineKey, PlayerSettings.enginePriorityKey,
        PlayerSettings.externalPlayerKey, PlayerSettings.externalPlayerScopeKey, PlayerSettings.liveSurfModeKey,
        PlayerSettings.tvRemoteSwipesKey, PlayerSettings.tvGuidePreviewModeKey, PlayerSettings.deinterlaceKey,
        PlayerSettings.StreamInfo.enabledKey, PlayerSettings.StreamInfo.detailLevelKey,
        PlayerSettings.KSPlayer.accurateSeekKey, PlayerSettings.KSPlayer.adaptiveKey,
        PlayerSettings.KSPlayer.asyncDecompressionKey, PlayerSettings.KSPlayer.autoDeinterlaceKey,
        PlayerSettings.KSPlayer.autoPipKey, PlayerSettings.KSPlayer.autoRotateKey,
        PlayerSettings.KSPlayer.codecLowDelayKey,
        PlayerSettings.KSPlayer.hardwareDecodeKey, PlayerSettings.KSPlayer.liveBufferKey,
        PlayerSettings.KSPlayer.loopPlayKey, PlayerSettings.KSPlayer.maxBufferKey, PlayerSettings.KSPlayer.noBufferKey,
        PlayerSettings.KSPlayer.primaryEngineKey, PlayerSettings.KSPlayer.secondOpenKey,
        PlayerSettings.KSPlayer.systemProxyKey, PlayerSettings.KSPlayer.vodBufferKey,
        PlayerSettings.Lume.analyzeDurationKey, PlayerSettings.Lume.audioQueueDepthKey,
        PlayerSettings.Lume.deinterlaceModeKey, PlayerSettings.Lume.deinterlaceRateKey,
        PlayerSettings.Lume.hardwareDecodeKey, PlayerSettings.Lume.httpReconnectKey, PlayerSettings.Lume.ioTimeoutKey,
        PlayerSettings.Lume.liveBufferKey, PlayerSettings.Lume.probeSizeKey, PlayerSettings.Lume.stallThresholdKey,
        PlayerSettings.Lume.videoQueueDepthKey, PlayerSettings.Lume.vodBufferKey,
        PlayerSettings.VLC.clockJitterKey, PlayerSettings.VLC.clockSynchroKey, PlayerSettings.VLC.decodeThreadsKey,
        PlayerSettings.VLC.deinterlaceModeKey, PlayerSettings.VLC.dropLateFramesKey,
        PlayerSettings.VLC.hardwareDecodeKey, PlayerSettings.VLC.httpReconnectKey, PlayerSettings.VLC.liveBufferKey,
        PlayerSettings.VLC.skipFramesKey, PlayerSettings.VLC.vodBufferKey,
        LiveTVToolbarSettings.showsRecordingsKey, LiveTVToolbarSettings.showsMultiViewKey,
        RecordingServerSetup.showsRecordingsInLiveTVRailKey,
        // Lume 3.1: AetherEngine's options, like the other engines'
        PlayerSettings.Aether.analyzeDurationKey, PlayerSettings.Aether.audioBridgeModeKey,
        PlayerSettings.Aether.audioDelayKey, PlayerSettings.Aether.decodePathKey,
        PlayerSettings.Aether.deinterlaceFieldRateKey, PlayerSettings.Aether.deinterlaceModeKey,
        PlayerSettings.Aether.dynamicRangeKey, PlayerSettings.Aether.escalateToSoftwareKey,
        PlayerSettings.Aether.forwardBufferSegmentsKey, PlayerSettings.Aether.liveJoinProfileKey,
        PlayerSettings.Aether.matchContentKey, PlayerSettings.Aether.nativeRemoteHLSKey,
        PlayerSettings.Aether.prepareNativeSubtitlesKey, PlayerSettings.Aether.probeSizeKey,
        PlayerSettings.Aether.upscaleLowResolutionKey,
        // Lume 3.3: the skip buttons' interval (an Apple TV's default differs from an iPhone's)
        PlayerSettings.Playback.skipIntervalKey,
        // Lume 3.4: AetherEngine's 1080p upscaling, untagged HDR and bitmap subtitle text, like its other options;
        // the Apple TV guide preview's sound, like its size
        PlayerSettings.Aether.upscaleFullHDKey, PlayerSettings.Aether.untaggedVideoColorKey,
        PlayerSettings.Aether.bitmapSubtitleTextKey, PlayerSettings.tvGuidePreviewSoundKey,
        // Lume 3.5: the tab bar's order and the Home tab switch (Settings › Library › Tabs), like the Home screen's
        // sections; Lume keeps them on the device, ours shares them between devices of a kind
        TabLayoutSettings.orderKey, TabLayoutSettings.homeEnabledKey,
        // Lume 3.6: how far back the guide reaches (Lume keeps it on the device; it decides how much guide each device
        // stores), the guide or episodes under the player in portrait (iPhone), and how far a live channel pauses
        // (a buffer on the device), each shared between devices of a kind
        LiveTVGuideSettings.historyHoursKey, PlayerSettings.Playback.portraitCompanionKey,
        PlayerSettings.Timeshift.windowMinutesKey
    ]

    /// Left to the device by our sync. The Live TV rail switches are synced by Lume itself since 2.5, account-wide
    /// (`SyncedLiveTVPreferences` in iCloud): ours as well would fight it.
    static let deviceOnly: [String] = [
        DownloadManager.autoDeleteKey, DownloadManager.maxConcurrentKey, PlaylistSelectionStore.key,
        ProfileSettings.askOnStartupKey, DebugLogSettings.enabledKey, "tv.quickSwitch.hintShown.v1",
        RecordingServerSetup.disclosureAcknowledgedKey,
        LiveTVRailSettings.showsFavoritesKey, LiveTVRailSettings.showsRecentlyWatchedKey,
        GFEnhancePlan.settingKey, // an experiment, switched on one Apple TV at a time
        // Lume 3.0: Lume Cloud's notices, each about this device
        LumeCloudSettings.Key.movedNoticePending, LumeCloudSettings.Key.movedNoticeShown,
        LumeCloudSettings.Key.recoveryKeyViewed,
        // Lume 3.1: Hue lights follow the picture on this Apple TV, paired with its own bridge and room
        PlayerSettings.Hue.enabledKey, PlayerSettings.Hue.intensityKey, PlayerSettings.Hue.entertainmentAreaKey,
        // Lume GF: the Apple TV's Settings opens where it was left, each device its own
        GFSettingsPlace.lastCategoryKey,
        // Lume 3.3: where a Mac opens a stream (its own window or the library's)
        PlayerSettings.macPlayerPresentationKey,
        // Lume GF: films and series on this Apple TV or not (GFTVFilms), each device its own
        GFCatalogPlan.tvFilmsAndSeriesKey
    ]
}
