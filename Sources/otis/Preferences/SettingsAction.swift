enum SettingsAction {
    case openSetup
    case openPreferences(PreferencesDestination)
    case sourceChanged(KeybindingListener.KeyBinding)
    case modeSwitchChanged(KeybindingListener.KeyBinding)
    case modeChanged(DictationMode)
    case modelChanged(ModelSpec)
    case micChanged(uid: String?, name: String?)
}
