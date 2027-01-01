// The designs, by the name of their file, in the order they are offered.
import 'aurora.dart';
import 'blueprint.dart';
import 'botanica.dart';
import 'common.dart';
import 'ledger.dart';
import 'orbit.dart';
import 'overprint.dart';
import 'poster.dart';
import 'ridgeline.dart';
import 'still_water.dart';
import 'swiss.dart';

export 'common.dart';

final designs = <String, Presentation Function()>{
  'aurora': aurora,
  'swiss': swiss,
  'ridgeline': ridgeline,
  'blueprint': blueprint,
  'overprint': overprint,
  'still-water': stillWater,
  'poster': poster,
  'orbit': orbit,
  'botanica': botanica,
  'ledger': ledger,
};
