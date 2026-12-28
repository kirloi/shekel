use std::time::Duration;

/// The only way Shekel reaches the network. Nothing about a request is written to
/// disk, and there are no cookies. Neither API redirects, so a redirect would only take
/// the key or an image elsewhere.
pub(crate) fn agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .https_only(true)
        .max_redirects(0)
        .max_redirects_will_error(false)
        .http_status_as_error(false)
        // GitHub wants a name. This one says nothing about the system.
        .user_agent("Shekel")
        .timeout_global(Some(Duration::from_secs(120)))
        .build()
        .new_agent()
}

/// For a new version of Shekel. GitHub does send elsewhere for its files, and there is
/// nothing of the user's in the request.
pub(crate) fn download_agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .https_only(true)
        .user_agent("Shekel")
        .timeout_global(Some(Duration::from_secs(1800)))
        .build()
        .new_agent()
}
