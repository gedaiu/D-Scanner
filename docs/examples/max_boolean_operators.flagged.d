bool canShip(bool paid, bool packed, bool open, bool staffed)
{
	if (paid && packed && open && staffed) return true; /+
	    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ [warn]: Condition has 3 boolean operators; the maximum is 2. +/
	return false;
}
