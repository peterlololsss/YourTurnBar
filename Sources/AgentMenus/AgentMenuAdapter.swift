/// The host renders native menu entries and hands a user choice back to its owner.
/// Publish changes and complete requests on the main queue. Never display a vendor menu to refresh.
public protocol AgentMenuAdapter: AnyObject {
    var onChange: (() -> Void)? { get set }
    func refresh(_ completion: @escaping (Result<MenuSnapshot, MenuFailure>) -> Void)
    func perform(_ path: [Int], in shown: MenuSnapshot, completion: @escaping (MenuFailure?) -> Void)
}
