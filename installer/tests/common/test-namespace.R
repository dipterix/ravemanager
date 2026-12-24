test_that("withr and yaml, which the tests reach through asNamespace(), are installed with RAVE", {
  # DESCRIPTION does not declare them; these tests need them, and RAVE's
  # installation brings them (rave_suggests)
  expect_true(all(c("withr", "yaml") %in% rave_suggests))
})
