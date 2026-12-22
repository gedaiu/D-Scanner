module retry;

/* Retry once with the same identifier so the server can discard duplicates. */
enum maxAttempts = 2;
