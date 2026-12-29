# The API sends one price per row when a request names `odds_format`, and from
# February 1, 2027 also when it names none. The columns the help pages promise
# are there either way.

one_price_rows <- function(field, values) {
  rows <- sprintf(
    '{"id": "row-%d", "selection": "%s", "%s": %s, "is_live": false}',
    seq_along(values), LETTERS[seq_along(values)], field, values
  )
  sprintf('{"data": [%s]}', paste(rows, collapse = ", "))
}

american <- c(-145, 130, -10000, 100)
decimal <- c(1.69, 2.3, 1.01, 2)
probability <- c(0.5918, 0.4348, 0.9901, 0.5)

test_that("sharpapi_odds() has all three prices, whichever one the API sends", {
  withr::local_envvar(SHARPAPI_KEY = "test-key-123")
  sent <- list(odds_american = american, odds_decimal = decimal, odds_probability = probability)

  for (field in names(sent)) {
    got <- capture_request(one_price_rows(field, sent[[field]]), sharpapi_odds(limit = 4))$value

    # The prices stand where the one price was, between `selection` and `is_live`.
    expect_identical(
      names(got),
      c("id", "selection", "odds_american", "odds_decimal", "odds_probability", "is_live")
    )
    expect_equal(got[[field]], sent[[field]], info = field)
    # A price that was sent rounded gives the others within a rounding step.
    expect_equal(got$odds_american, american, tolerance = 0.002, info = field)
    expect_equal(got$odds_decimal, decimal, tolerance = 0.001, info = field)
    expect_equal(got$odds_probability, probability, tolerance = 0.001, info = field)
  }
})

test_that("American prices give the decimal and the probability the API sends", {
  got <- fill_prices(data.frame(odds_american = american))
  expect_equal(got$odds_decimal, decimal)
  expect_equal(got$odds_probability, probability)

  # Ties, which the API rounds up: 1.3125, 1.0125 and 0.15625.
  ties <- fill_prices(data.frame(odds_american = c(-320, -8000, 540)))
  expect_equal(ties$odds_decimal, c(1.313, 1.013, 6.4))
  expect_equal(ties$odds_probability, c(0.7619, 0.9877, 0.1563))
})

test_that("rows with all prices, or with none, stay as they are", {
  full <- data.frame(odds_american = -145, odds_decimal = 1.7, odds_probability = 0.59)
  none <- data.frame(event_id = "evt-1", profit_percent = 1.8)
  empty <- as.data.frame(list())

  expect_identical(fill_prices(full), full)
  expect_identical(fill_prices(none), none)
  expect_identical(fill_prices(empty), empty)
})

test_that("a missing price stays missing, and no price is 0", {
  got <- fill_prices(data.frame(odds_american = c(NA, 0, 150)))
  expect_equal(got$odds_decimal, c(NA, 0, 2.5))
  expect_equal(got$odds_probability, c(NA, 0, 0.4))

  expect_equal(fill_prices(data.frame(odds_decimal = c(1, 2.5)))$odds_american, c(0, 150))
  expect_equal(fill_prices(data.frame(odds_probability = c(0, 1, 0.4)))$odds_american, c(0, 0, 150))
})

test_that("sharpapi_ev() and the legs of sharpapi_arbitrage() have all three prices", {
  withr::local_envvar(SHARPAPI_KEY = "test-key-123")
  ev <- capture_request(one_price_rows("odds_american", american), sharpapi_ev())$value
  expect_equal(ev$odds_decimal, decimal)

  arb <- capture_request('{"data": [
    {"event_id": "evt-1", "profit_percent": 1.8, "legs": [
      {"sportsbook": "draftkings", "odds_american": -145},
      {"sportsbook": "fanduel", "odds_american": 160}
    ]}
  ]}', sharpapi_arbitrage())$value
  expect_equal(arb$legs[[1]]$odds_decimal, c(1.69, 2.6))
  expect_equal(arb$legs[[1]]$odds_probability, c(0.5918, 0.3846))
})

test_that("odds grouped by event have all three prices in each group", {
  withr::local_envvar(SHARPAPI_KEY = "test-key-123")
  got <- capture_request('{"data": [
    {"event_id": "evt-1", "odds": [{"id": "row-1", "odds_decimal": 2.5}]},
    {"event_id": "evt-2", "odds": [{"id": "row-2", "odds_decimal": 1.5}, {"id": "row-3", "odds_decimal": 3}]}
  ]}', sharpapi_odds(group_by = "event"))$value
  expect_equal(got$odds[[1]]$odds_american, 150)
  expect_equal(got$odds[[2]]$odds_american, c(-200, 200))
})

test_that("the best price per selection still sorts by the decimal price", {
  withr::local_envvar(SHARPAPI_KEY = "test-key-123")
  odds <- capture_request('{"data": [
    {"selection": "Yankees", "sportsbook": "pinnacle", "odds_american": -145},
    {"selection": "Yankees", "sportsbook": "fanduel", "odds_american": -130}
  ]}', sharpapi_odds())$value
  ml <- odds[order(-odds$odds_decimal), ]
  expect_identical(ml$sportsbook[!duplicated(ml$selection)], "fanduel")
})
