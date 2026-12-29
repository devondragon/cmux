/// Fork: what of a request the handlers get to see.
extension MobileHostRPCRequest {
    /// The request without its account credentials when a paired Mac sent it.
    ///
    /// Its key is all that a paired Mac proves, and `RemoteMacRequestRules` checks only parameters.
    /// So nothing may act on a ticket or an account token that it adds.
    func readable(by authorization: MobileHostConnectionAuthorizationContext) -> MobileHostRPCRequest {
        guard case .pairedMac = authorization else { return self }
        return MobileHostRPCRequest(id: id, method: method, params: params, auth: nil)
    }
}
