bool canShip(bool paid, bool packed, bool open, bool staffed)
{
	const ready = paid && packed;
	return ready && open && staffed;
}
