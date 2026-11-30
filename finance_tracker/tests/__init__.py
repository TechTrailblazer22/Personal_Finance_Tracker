import os

# Sign-in rate limits have their own tests that switch them back on; elsewhere they would only get in the way
os.environ.setdefault("RATE_LIMIT_DISABLED", "1")

"""Tests package for Personal Finance Tracker."""
