use crate::http::server::common::error::AppError;
use bytes::Bytes;
use http_body_util::{BodyExt, LengthLimitError, Limited};
use hyper::body::Incoming;
use hyper::StatusCode;
use serde::de::DeserializeOwned;

/// The body limit of requests carrying a few short fields (register, nonce, show).
pub(crate) const SMALL_JSON_BODY_LIMIT: usize = 64 * 1024;

/// The body limit of `prepare-upload`: its size grows with the number of files
/// (a few hundred bytes each) and a text message is sent inline as `preview`.
pub(crate) const PREPARE_UPLOAD_BODY_LIMIT: usize = 64 * 1024 * 1024;

pub(crate) trait CollectToJson {
    /// Buffers the body, which is refused with `413 Payload Too Large` as soon
    /// as it exceeds `limit` bytes: anyone on the network can send a request,
    /// so an unbounded body would let them exhaust the memory.
    async fn collect_limited(self, limit: usize) -> Result<Bytes, AppError>;

    async fn collect_to_json<T: DeserializeOwned>(self, limit: usize) -> Result<T, AppError>;
}

impl CollectToJson for Incoming {
    async fn collect_limited(self, limit: usize) -> Result<Bytes, AppError> {
        match Limited::new(self, limit).collect().await {
            Ok(collected) => Ok(collected.to_bytes()),
            Err(err) if err.is::<LengthLimitError>() => {
                tracing::warn!("Refusing a request body larger than {limit} bytes");
                Err(AppError::Status(StatusCode::PAYLOAD_TOO_LARGE))
            }
            Err(err) => match err.downcast::<hyper::Error>() {
                Ok(err) => Err(AppError::Hyper(*err)),
                Err(err) => {
                    tracing::warn!("Failed to read the request body: {err:#}");
                    Err(AppError::BadRequest("Invalid body".to_string()))
                }
            },
        }
    }

    async fn collect_to_json<T: DeserializeOwned>(self, limit: usize) -> Result<T, AppError> {
        let bytes = self.collect_limited(limit).await?;
        serde_json::from_slice::<T>(&bytes).map_err(|err| {
            tracing::warn!("Failed to parse JSON body: {err:#}");
            AppError::BadRequest("Invalid JSON body".to_string())
        })
    }
}
