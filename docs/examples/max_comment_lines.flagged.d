module retry;

/* Requests can time out. /+
^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Comment has 7 lines; the maximum is 5. +/
 * A timeout may leave the request pending.
 * Keep its identifier for the second attempt.
 * The server can then discard duplicates.
 * Give up after the second attempt.
 */
enum maxAttempts = 2;
