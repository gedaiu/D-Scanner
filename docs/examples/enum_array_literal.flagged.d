enum weights = [2, 3, 5]; /+
               ^^^^^^^^^ [warn]: This enum may lead to unnecessary allocation at run-time. Use 'static immutable weights = [ ...' instead. +/
