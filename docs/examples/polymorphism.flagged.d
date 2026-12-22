enum Kind { letter, parcel, crate }
struct Shipment { Kind kind; }

int fee(Shipment shipment)
{
	final switch (shipment.kind) /+
	      ^^^^^^ [warn]: Dispatch on `kind`; consider polymorphism instead. +/
	{
	case Kind.letter: return 1;
	case Kind.parcel: return 5;
	case Kind.crate: return 20;
	}
}
