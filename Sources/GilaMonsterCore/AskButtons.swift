/// The visual treatment and Return eligibility of the three decisions on a session ask.
public enum AskButtons {
    public enum Choice { case deny, allow, allowForToday }

    public static func style(for choice: Choice) -> (isFilled: Bool, isDefault: Bool) {
        switch choice {
        case .deny: (true, true)
        case .allow, .allowForToday: (false, false)
        }
    }
}
