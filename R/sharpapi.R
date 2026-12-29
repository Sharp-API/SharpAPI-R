BASE_URL <- "https://api.sharpapi.io/api/v1"

sharpapi_key <- function() {
  key <- Sys.getenv("SHARPAPI_KEY")
  if (!nzchar(key)) {
    stop("Set SHARPAPI_KEY. Get a free key at https://sharpapi.io", call. = FALSE)
  }
  key
}

sharpapi_get <- function(path, ...) {
  params <- list(...)
  req <- httr2::request(paste0(BASE_URL, path))
  # `.redact` keeps the key out of a printed request AND out of the request
  # object httr2 attaches to its error conditions. The realistic leak is not an
  # attacker: it is a user hitting an error and sharing `dput(err)` or
  # `err$request` in a bug report.
  #
  # Keeping it out of the OBJECT, rather than only out of the printed form,
  # needs httr2 >= 1.2.0: from that version a redacted header is stored behind
  # a weak reference, which does not serialise. httr2 1.0.0-1.1.2 accept
  # `.redact` and mask the header when printing, but still store the plaintext
  # in `req$headers`, so `dput()`, `saveRDS()` or a saved error condition hand
  # the key over. That is why DESCRIPTION floors httr2 at 1.2.0; lowering it
  # silently turns the redaction below into print-time cosmetics.
  req <- httr2::req_headers(req, `X-API-Key` = sharpapi_key(), .redact = "X-API-Key")
  req <- httr2::req_user_agent(req, "sharpapi-r (https://github.com/Sharp-API/SharpAPI-R)")
  # Do not follow redirects. curl forwards custom headers to the redirect target
  # (it strips `Authorization` across hosts, but not an arbitrary header such as
  # `X-API-Key`), so one misconfigured redirect would hand the user's key to
  # whoever operates the destination. Every endpoint here is a fixed path on one
  # HTTPS origin, so there is no legitimate redirect to follow.
  req <- httr2::req_options(req, followlocation = FALSE)
  if (length(params) > 0) {
    req <- do.call(httr2::req_url_query, c(list(req), params))
  }
  resp <- tryCatch(
    httr2::req_perform(req),
    error = function(cnd) {
      # Re-raise WITHOUT chaining the original condition. httr2 attaches the
      # request to HTTP and transport errors, and a chained condition survives
      # `try()`, `saveRDS()` and `dput()`. Redaction covers printing; dropping
      # the chain covers serialisation.
      status <- tryCatch(httr2::resp_status(cnd$resp), error = function(e) NA_integer_)
      detail <- tryCatch(httr2::resp_body_string(cnd$resp), error = function(e) "")
      msg <- if (!is.na(status)) {
        paste0("SharpAPI request failed (HTTP ", status, ").")
      } else {
        "SharpAPI request failed: could not reach the API."
      }
      if (nzchar(detail)) {
        msg <- paste0(msg, " Response: ", substr(detail, 1, 200))
      }
      stop(msg, call. = FALSE)
    }
  )
  # `fromJSON()` treats a bare URL or an existing file path as a source to fetch
  # or read, so a response body that is not JSON could trigger a further request
  # or a local file read. `parse_json()` only ever parses the literal string.
  # The three `simplify*` arguments reproduce `fromJSON()`'s default shape, which
  # the exported functions rely on when they call `as.data.frame()`.
  jsonlite::parse_json(
    httr2::resp_body_string(resp),
    simplifyVector = TRUE,
    simplifyDataFrame = TRUE,
    simplifyMatrix = TRUE
  )
}

# The three forms of one price, under the API's names.
PRICE_COLUMNS <- c("odds_american", "odds_decimal", "odds_probability")

# As the API rounds: a tie goes up, so -320 is 1.313. `round()` takes 1.3125 to
# the even digit, 1.312.
round_up_ties <- function(x, digits) floor(x * 10^digits + 0.5) / 10^digits

# `rows` with all three prices if they carry one of them, else as they are.
#
# The API sends the price in one format: the one `odds_format` names, American
# by default from February 1, 2027. The two others are worked out from it and
# rounded as the API rounds them, decimal to 3 places and probability to 4. A
# price outside its range (American 0, decimal 1, probability 0 or 1) is no
# price, and the others are 0 then. A missing price stays missing.
fill_prices <- function(rows) {
  if (!is.data.frame(rows)) return(rows)
  # Rows inside rows: the sides of an arbitrage row, and the prices of an event
  # when odds are grouped by event. Each is a list column of data frames.
  for (name in intersect(c("legs", "odds"), names(rows))) {
    if (is.list(rows[[name]])) rows[[name]] <- lapply(rows[[name]], fill_prices)
  }

  sent <- intersect(PRICE_COLUMNS, names(rows))
  if (length(sent) != 1L) return(rows)
  price <- as.numeric(rows[[sent]])
  decimal <- switch(sent,
    odds_american = ifelse(price > 0, 1 + price / 100, 1 - 100 / price),
    odds_decimal = price,
    odds_probability = 1 / price
  )
  is_price <- is.finite(decimal) & decimal > 1
  worked_out <- list(
    odds_american = round(ifelse(decimal >= 2, 100 * (decimal - 1), -100 / (decimal - 1))),
    odds_decimal = round_up_ties(decimal, 3),
    odds_probability = round_up_ties(1 / decimal, 4)
  )
  at <- match(sent, names(rows))
  for (name in setdiff(PRICE_COLUMNS, sent)) {
    rows[[name]] <- ifelse(is.na(price), NA_real_, ifelse(is_price, worked_out[[name]], 0))
  }
  # Together and in the API's order, where the one price was.
  rows[append(setdiff(names(rows), PRICE_COLUMNS), PRICE_COLUMNS, after = at - 1L)]
}

#' List sports with live event counts
#'
#' @return A data frame with one row per sport. Columns include `id`,
#'   `name`, `numerical_id`, `event_count` and `live_count`.
#' @examples
#' # Toy example. A canned response stands in for the API, so this block runs
#' # offline -- no key, no network -- and returns the same shape a live call does.
#' if (requireNamespace("withr", quietly = TRUE)) {
#'   json <- '{"data": [
#'     {"id": "baseball", "name": "Baseball", "numerical_id": 3,
#'      "event_count": 51, "live_count": 4}
#'   ]}'
#'   mock <- function(req) {
#'     httr2::response(
#'       status_code = 200L,
#'       headers = list(`Content-Type` = "application/json"),
#'       body = charToRaw(json)
#'     )
#'   }
#'   withr::with_envvar(c(SHARPAPI_KEY = "toy-key"), {
#'     httr2::with_mocked_responses(mock, sharpapi_sports())
#'   })
#' }
#'
#' \donttest{
#' # Requires SHARPAPI_KEY to be set; get a free key at https://sharpapi.io
#' if (nzchar(Sys.getenv("SHARPAPI_KEY"))) {
#'   sports <- sharpapi_sports()
#'   head(sports)
#' }
#' }
#' @export
sharpapi_sports <- function() {
  as.data.frame(sharpapi_get("/sports")$data)
}

#' Current odds as a data frame
#'
#' @param ... Filters passed to the API, e.g. sport = "soccer",
#'   league = "mlb", sportsbook = "pinnacle", market_type = "moneyline",
#'   limit = 200.
#' @return A data frame with one row per odds line. Columns include
#'   `event_id`, `sportsbook`, `market_type`, `selection`, `odds_american`,
#'   `odds_decimal` and `odds_probability`.
#' @examples
#' # Toy example. A canned response stands in for the API, so this block runs
#' # offline -- no key, no network -- and returns the same shape a live call does.
#' if (requireNamespace("withr", quietly = TRUE)) {
#'   json <- '{"data": [
#'     {"event_id": "evt-1", "sportsbook": "pinnacle",
#'      "market_type": "moneyline", "selection": "Yankees",
#'      "odds_american": -145, "odds_decimal": 1.69,
#'      "odds_probability": 0.5918}
#'   ]}'
#'   mock <- function(req) {
#'     httr2::response(
#'       status_code = 200L,
#'       headers = list(`Content-Type` = "application/json"),
#'       body = charToRaw(json)
#'     )
#'   }
#'   withr::with_envvar(c(SHARPAPI_KEY = "toy-key"), {
#'     httr2::with_mocked_responses(mock, sharpapi_odds(sport = "baseball", limit = 5))
#'   })
#' }
#'
#' \donttest{
#' if (nzchar(Sys.getenv("SHARPAPI_KEY"))) {
#'   odds <- sharpapi_odds(sport = "baseball", limit = 5)
#'   head(odds)
#' }
#' }
#' @export
sharpapi_odds <- function(...) {
  fill_prices(as.data.frame(sharpapi_get("/odds", ...)$data))
}

#' Positive expected value opportunities
#'
#' Requires a Pro tier key or higher.
#'
#' @param ... Filters passed to the API.
#' @return A data frame with one row per +EV opportunity. Columns include
#'   `event_id`, `sportsbook`, `market_type`, `selection` and `ev_percentage`.
#'   A key below the Pro tier raises an HTTP error rather than returning an
#'   empty frame.
#' @examples
#' # Toy example. A canned response stands in for the API, so this block runs
#' # offline -- no key, no network -- and returns the same shape a live call does.
#' if (requireNamespace("withr", quietly = TRUE)) {
#'   json <- '{"data": [
#'     {"event_id": "evt-1", "sportsbook": "draftkings",
#'      "market_type": "moneyline", "selection": "Yankees",
#'      "ev_percentage": 3.42}
#'   ]}'
#'   mock <- function(req) {
#'     httr2::response(
#'       status_code = 200L,
#'       headers = list(`Content-Type` = "application/json"),
#'       body = charToRaw(json)
#'     )
#'   }
#'   withr::with_envvar(c(SHARPAPI_KEY = "toy-key"), {
#'     httr2::with_mocked_responses(mock, sharpapi_ev(sport = "baseball"))
#'   })
#' }
#'
#' \donttest{
#' if (nzchar(Sys.getenv("SHARPAPI_KEY"))) {
#'   ev <- sharpapi_ev(sport = "baseball")
#'   head(ev)
#' }
#' }
#' @export
sharpapi_ev <- function(...) {
  fill_prices(as.data.frame(sharpapi_get("/opportunities/ev", ...)$data))
}

#' Arbitrage opportunities
#'
#' Requires a Hobby tier key or higher.
#'
#' @param ... Filters passed to the API.
#' @return A data frame with one row per arbitrage opportunity. Columns
#'   include `event_id`, `sport`, `market_type` and `profit_percent`. The
#'   individual sides live in a nested `legs` column rather than as top-level
#'   fields. A key below the Hobby tier raises an HTTP error rather than
#'   returning an empty frame.
#' @examples
#' # Toy example. A canned response stands in for the API, so this block runs
#' # offline -- no key, no network -- and returns the same shape a live call does.
#' if (requireNamespace("withr", quietly = TRUE)) {
#'   json <- '{"data": [
#'     {"event_id": "evt-1", "sport": "baseball",
#'      "market_type": "moneyline", "profit_percent": 1.8}
#'   ]}'
#'   mock <- function(req) {
#'     httr2::response(
#'       status_code = 200L,
#'       headers = list(`Content-Type` = "application/json"),
#'       body = charToRaw(json)
#'     )
#'   }
#'   withr::with_envvar(c(SHARPAPI_KEY = "toy-key"), {
#'     httr2::with_mocked_responses(mock, sharpapi_arbitrage(sport = "baseball"))
#'   })
#' }
#'
#' \donttest{
#' if (nzchar(Sys.getenv("SHARPAPI_KEY"))) {
#'   arb <- sharpapi_arbitrage(sport = "baseball")
#'   head(arb)
#' }
#' }
#' @export
sharpapi_arbitrage <- function(...) {
  fill_prices(as.data.frame(sharpapi_get("/opportunities/arbitrage", ...)$data))
}
