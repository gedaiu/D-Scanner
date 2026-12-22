int twice(int count) { return count * 2; } /+
    ^^^^^ [warn]: Function `twice` is declared above its first caller `batchSize`; move it below. +/

int batchSize() { return twice(8); }
