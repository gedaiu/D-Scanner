interface Shipment { int fee(); }

class Letter : Shipment { int fee() { return 1; } }
class Parcel : Shipment { int fee() { return 5; } }
class Crate : Shipment { int fee() { return 20; } }
