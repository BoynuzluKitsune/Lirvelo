use crate::api::simple::require_online_consent;

pub(crate) trait ConsentRequest {
    fn send_with_consent(self) -> Result<reqwest::blocking::Response, String>;
}

impl ConsentRequest for reqwest::blocking::RequestBuilder {
    fn send_with_consent(self) -> Result<reqwest::blocking::Response, String> {
        require_online_consent()?;
        self.send().map_err(|error| error.to_string())
    }
}
