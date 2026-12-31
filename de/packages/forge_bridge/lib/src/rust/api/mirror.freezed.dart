// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'mirror.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$Event {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Event()';
}


}

/// @nodoc
class $EventCopyWith<$Res>  {
$EventCopyWith(Event _, $Res Function(Event) __);
}


/// Adds pattern-matching-related methods to [Event].
extension EventPatterns on Event {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Event_Workspaces value)?  workspaces,TResult Function( Event_Toplevels value)?  toplevels,TResult Function( Event_Outputs value)?  outputs,TResult Function( Event_Shell value)?  shell,TResult Function( Event_Locked value)?  locked,TResult Function( Event_KeepAwake value)?  keepAwake,TResult Function( Event_ConfigReloaded value)?  configReloaded,TResult Function( Event_DockLanded value)?  dockLanded,TResult Function( Event_FocusAsk value)?  focusAsk,TResult Function( Event_Backdrop value)?  backdrop,TResult Function( Event_IconsChanged value)?  iconsChanged,TResult Function( Event_Daemon value)?  daemon,TResult Function( Event_Notification value)?  notification,TResult Function( Event_NotificationClosed value)?  notificationClosed,TResult Function( Event_Osd value)?  osd,TResult Function( Event_WallpaperChanged value)?  wallpaperChanged,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Event_Workspaces() when workspaces != null:
return workspaces(_that);case Event_Toplevels() when toplevels != null:
return toplevels(_that);case Event_Outputs() when outputs != null:
return outputs(_that);case Event_Shell() when shell != null:
return shell(_that);case Event_Locked() when locked != null:
return locked(_that);case Event_KeepAwake() when keepAwake != null:
return keepAwake(_that);case Event_ConfigReloaded() when configReloaded != null:
return configReloaded(_that);case Event_DockLanded() when dockLanded != null:
return dockLanded(_that);case Event_FocusAsk() when focusAsk != null:
return focusAsk(_that);case Event_Backdrop() when backdrop != null:
return backdrop(_that);case Event_IconsChanged() when iconsChanged != null:
return iconsChanged(_that);case Event_Daemon() when daemon != null:
return daemon(_that);case Event_Notification() when notification != null:
return notification(_that);case Event_NotificationClosed() when notificationClosed != null:
return notificationClosed(_that);case Event_Osd() when osd != null:
return osd(_that);case Event_WallpaperChanged() when wallpaperChanged != null:
return wallpaperChanged(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Event_Workspaces value)  workspaces,required TResult Function( Event_Toplevels value)  toplevels,required TResult Function( Event_Outputs value)  outputs,required TResult Function( Event_Shell value)  shell,required TResult Function( Event_Locked value)  locked,required TResult Function( Event_KeepAwake value)  keepAwake,required TResult Function( Event_ConfigReloaded value)  configReloaded,required TResult Function( Event_DockLanded value)  dockLanded,required TResult Function( Event_FocusAsk value)  focusAsk,required TResult Function( Event_Backdrop value)  backdrop,required TResult Function( Event_IconsChanged value)  iconsChanged,required TResult Function( Event_Daemon value)  daemon,required TResult Function( Event_Notification value)  notification,required TResult Function( Event_NotificationClosed value)  notificationClosed,required TResult Function( Event_Osd value)  osd,required TResult Function( Event_WallpaperChanged value)  wallpaperChanged,}){
final _that = this;
switch (_that) {
case Event_Workspaces():
return workspaces(_that);case Event_Toplevels():
return toplevels(_that);case Event_Outputs():
return outputs(_that);case Event_Shell():
return shell(_that);case Event_Locked():
return locked(_that);case Event_KeepAwake():
return keepAwake(_that);case Event_ConfigReloaded():
return configReloaded(_that);case Event_DockLanded():
return dockLanded(_that);case Event_FocusAsk():
return focusAsk(_that);case Event_Backdrop():
return backdrop(_that);case Event_IconsChanged():
return iconsChanged(_that);case Event_Daemon():
return daemon(_that);case Event_Notification():
return notification(_that);case Event_NotificationClosed():
return notificationClosed(_that);case Event_Osd():
return osd(_that);case Event_WallpaperChanged():
return wallpaperChanged(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Event_Workspaces value)?  workspaces,TResult? Function( Event_Toplevels value)?  toplevels,TResult? Function( Event_Outputs value)?  outputs,TResult? Function( Event_Shell value)?  shell,TResult? Function( Event_Locked value)?  locked,TResult? Function( Event_KeepAwake value)?  keepAwake,TResult? Function( Event_ConfigReloaded value)?  configReloaded,TResult? Function( Event_DockLanded value)?  dockLanded,TResult? Function( Event_FocusAsk value)?  focusAsk,TResult? Function( Event_Backdrop value)?  backdrop,TResult? Function( Event_IconsChanged value)?  iconsChanged,TResult? Function( Event_Daemon value)?  daemon,TResult? Function( Event_Notification value)?  notification,TResult? Function( Event_NotificationClosed value)?  notificationClosed,TResult? Function( Event_Osd value)?  osd,TResult? Function( Event_WallpaperChanged value)?  wallpaperChanged,}){
final _that = this;
switch (_that) {
case Event_Workspaces() when workspaces != null:
return workspaces(_that);case Event_Toplevels() when toplevels != null:
return toplevels(_that);case Event_Outputs() when outputs != null:
return outputs(_that);case Event_Shell() when shell != null:
return shell(_that);case Event_Locked() when locked != null:
return locked(_that);case Event_KeepAwake() when keepAwake != null:
return keepAwake(_that);case Event_ConfigReloaded() when configReloaded != null:
return configReloaded(_that);case Event_DockLanded() when dockLanded != null:
return dockLanded(_that);case Event_FocusAsk() when focusAsk != null:
return focusAsk(_that);case Event_Backdrop() when backdrop != null:
return backdrop(_that);case Event_IconsChanged() when iconsChanged != null:
return iconsChanged(_that);case Event_Daemon() when daemon != null:
return daemon(_that);case Event_Notification() when notification != null:
return notification(_that);case Event_NotificationClosed() when notificationClosed != null:
return notificationClosed(_that);case Event_Osd() when osd != null:
return osd(_that);case Event_WallpaperChanged() when wallpaperChanged != null:
return wallpaperChanged(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int active,  List<Workspace> workspaces)?  workspaces,TResult Function( List<Toplevel> toplevels)?  toplevels,TResult Function( List<OutputInfo> outputs)?  outputs,TResult Function( ShellAction action)?  shell,TResult Function( bool locked)?  locked,TResult Function( bool enabled)?  keepAwake,TResult Function()?  configReloaded,TResult Function( int window,  int ms)?  dockLanded,TResult Function( int window)?  focusAsk,TResult Function( List<ScreenBackdrop> screens)?  backdrop,TResult Function()?  iconsChanged,TResult Function( DaemonState state)?  daemon,TResult Function( Notification notification)?  notification,TResult Function( int id)?  notificationClosed,TResult Function( OsdKind kind,  int value,  bool muted,  String label)?  osd,TResult Function( String path,  WallpaperPalette? palette)?  wallpaperChanged,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Event_Workspaces() when workspaces != null:
return workspaces(_that.active,_that.workspaces);case Event_Toplevels() when toplevels != null:
return toplevels(_that.toplevels);case Event_Outputs() when outputs != null:
return outputs(_that.outputs);case Event_Shell() when shell != null:
return shell(_that.action);case Event_Locked() when locked != null:
return locked(_that.locked);case Event_KeepAwake() when keepAwake != null:
return keepAwake(_that.enabled);case Event_ConfigReloaded() when configReloaded != null:
return configReloaded();case Event_DockLanded() when dockLanded != null:
return dockLanded(_that.window,_that.ms);case Event_FocusAsk() when focusAsk != null:
return focusAsk(_that.window);case Event_Backdrop() when backdrop != null:
return backdrop(_that.screens);case Event_IconsChanged() when iconsChanged != null:
return iconsChanged();case Event_Daemon() when daemon != null:
return daemon(_that.state);case Event_Notification() when notification != null:
return notification(_that.notification);case Event_NotificationClosed() when notificationClosed != null:
return notificationClosed(_that.id);case Event_Osd() when osd != null:
return osd(_that.kind,_that.value,_that.muted,_that.label);case Event_WallpaperChanged() when wallpaperChanged != null:
return wallpaperChanged(_that.path,_that.palette);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int active,  List<Workspace> workspaces)  workspaces,required TResult Function( List<Toplevel> toplevels)  toplevels,required TResult Function( List<OutputInfo> outputs)  outputs,required TResult Function( ShellAction action)  shell,required TResult Function( bool locked)  locked,required TResult Function( bool enabled)  keepAwake,required TResult Function()  configReloaded,required TResult Function( int window,  int ms)  dockLanded,required TResult Function( int window)  focusAsk,required TResult Function( List<ScreenBackdrop> screens)  backdrop,required TResult Function()  iconsChanged,required TResult Function( DaemonState state)  daemon,required TResult Function( Notification notification)  notification,required TResult Function( int id)  notificationClosed,required TResult Function( OsdKind kind,  int value,  bool muted,  String label)  osd,required TResult Function( String path,  WallpaperPalette? palette)  wallpaperChanged,}) {final _that = this;
switch (_that) {
case Event_Workspaces():
return workspaces(_that.active,_that.workspaces);case Event_Toplevels():
return toplevels(_that.toplevels);case Event_Outputs():
return outputs(_that.outputs);case Event_Shell():
return shell(_that.action);case Event_Locked():
return locked(_that.locked);case Event_KeepAwake():
return keepAwake(_that.enabled);case Event_ConfigReloaded():
return configReloaded();case Event_DockLanded():
return dockLanded(_that.window,_that.ms);case Event_FocusAsk():
return focusAsk(_that.window);case Event_Backdrop():
return backdrop(_that.screens);case Event_IconsChanged():
return iconsChanged();case Event_Daemon():
return daemon(_that.state);case Event_Notification():
return notification(_that.notification);case Event_NotificationClosed():
return notificationClosed(_that.id);case Event_Osd():
return osd(_that.kind,_that.value,_that.muted,_that.label);case Event_WallpaperChanged():
return wallpaperChanged(_that.path,_that.palette);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int active,  List<Workspace> workspaces)?  workspaces,TResult? Function( List<Toplevel> toplevels)?  toplevels,TResult? Function( List<OutputInfo> outputs)?  outputs,TResult? Function( ShellAction action)?  shell,TResult? Function( bool locked)?  locked,TResult? Function( bool enabled)?  keepAwake,TResult? Function()?  configReloaded,TResult? Function( int window,  int ms)?  dockLanded,TResult? Function( int window)?  focusAsk,TResult? Function( List<ScreenBackdrop> screens)?  backdrop,TResult? Function()?  iconsChanged,TResult? Function( DaemonState state)?  daemon,TResult? Function( Notification notification)?  notification,TResult? Function( int id)?  notificationClosed,TResult? Function( OsdKind kind,  int value,  bool muted,  String label)?  osd,TResult? Function( String path,  WallpaperPalette? palette)?  wallpaperChanged,}) {final _that = this;
switch (_that) {
case Event_Workspaces() when workspaces != null:
return workspaces(_that.active,_that.workspaces);case Event_Toplevels() when toplevels != null:
return toplevels(_that.toplevels);case Event_Outputs() when outputs != null:
return outputs(_that.outputs);case Event_Shell() when shell != null:
return shell(_that.action);case Event_Locked() when locked != null:
return locked(_that.locked);case Event_KeepAwake() when keepAwake != null:
return keepAwake(_that.enabled);case Event_ConfigReloaded() when configReloaded != null:
return configReloaded();case Event_DockLanded() when dockLanded != null:
return dockLanded(_that.window,_that.ms);case Event_FocusAsk() when focusAsk != null:
return focusAsk(_that.window);case Event_Backdrop() when backdrop != null:
return backdrop(_that.screens);case Event_IconsChanged() when iconsChanged != null:
return iconsChanged();case Event_Daemon() when daemon != null:
return daemon(_that.state);case Event_Notification() when notification != null:
return notification(_that.notification);case Event_NotificationClosed() when notificationClosed != null:
return notificationClosed(_that.id);case Event_Osd() when osd != null:
return osd(_that.kind,_that.value,_that.muted,_that.label);case Event_WallpaperChanged() when wallpaperChanged != null:
return wallpaperChanged(_that.path,_that.palette);case _:
  return null;

}
}

}

/// @nodoc


class Event_Workspaces extends Event {
  const Event_Workspaces({required this.active, required final  List<Workspace> workspaces}): _workspaces = workspaces,super._();
  

 final  int active;
 final  List<Workspace> _workspaces;
 List<Workspace> get workspaces {
  if (_workspaces is EqualUnmodifiableListView) return _workspaces;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_workspaces);
}


/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_WorkspacesCopyWith<Event_Workspaces> get copyWith => _$Event_WorkspacesCopyWithImpl<Event_Workspaces>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Workspaces&&(identical(other.active, active) || other.active == active)&&const DeepCollectionEquality().equals(other._workspaces, _workspaces));
}


@override
int get hashCode => Object.hash(runtimeType,active,const DeepCollectionEquality().hash(_workspaces));

@override
String toString() {
  return 'Event.workspaces(active: $active, workspaces: $workspaces)';
}


}

/// @nodoc
abstract mixin class $Event_WorkspacesCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_WorkspacesCopyWith(Event_Workspaces value, $Res Function(Event_Workspaces) _then) = _$Event_WorkspacesCopyWithImpl;
@useResult
$Res call({
 int active, List<Workspace> workspaces
});




}
/// @nodoc
class _$Event_WorkspacesCopyWithImpl<$Res>
    implements $Event_WorkspacesCopyWith<$Res> {
  _$Event_WorkspacesCopyWithImpl(this._self, this._then);

  final Event_Workspaces _self;
  final $Res Function(Event_Workspaces) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? active = null,Object? workspaces = null,}) {
  return _then(Event_Workspaces(
active: null == active ? _self.active : active // ignore: cast_nullable_to_non_nullable
as int,workspaces: null == workspaces ? _self._workspaces : workspaces // ignore: cast_nullable_to_non_nullable
as List<Workspace>,
  ));
}


}

/// @nodoc


class Event_Toplevels extends Event {
  const Event_Toplevels({required final  List<Toplevel> toplevels}): _toplevels = toplevels,super._();
  

 final  List<Toplevel> _toplevels;
 List<Toplevel> get toplevels {
  if (_toplevels is EqualUnmodifiableListView) return _toplevels;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_toplevels);
}


/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_ToplevelsCopyWith<Event_Toplevels> get copyWith => _$Event_ToplevelsCopyWithImpl<Event_Toplevels>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Toplevels&&const DeepCollectionEquality().equals(other._toplevels, _toplevels));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_toplevels));

@override
String toString() {
  return 'Event.toplevels(toplevels: $toplevels)';
}


}

/// @nodoc
abstract mixin class $Event_ToplevelsCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_ToplevelsCopyWith(Event_Toplevels value, $Res Function(Event_Toplevels) _then) = _$Event_ToplevelsCopyWithImpl;
@useResult
$Res call({
 List<Toplevel> toplevels
});




}
/// @nodoc
class _$Event_ToplevelsCopyWithImpl<$Res>
    implements $Event_ToplevelsCopyWith<$Res> {
  _$Event_ToplevelsCopyWithImpl(this._self, this._then);

  final Event_Toplevels _self;
  final $Res Function(Event_Toplevels) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? toplevels = null,}) {
  return _then(Event_Toplevels(
toplevels: null == toplevels ? _self._toplevels : toplevels // ignore: cast_nullable_to_non_nullable
as List<Toplevel>,
  ));
}


}

/// @nodoc


class Event_Outputs extends Event {
  const Event_Outputs({required final  List<OutputInfo> outputs}): _outputs = outputs,super._();
  

 final  List<OutputInfo> _outputs;
 List<OutputInfo> get outputs {
  if (_outputs is EqualUnmodifiableListView) return _outputs;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_outputs);
}


/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_OutputsCopyWith<Event_Outputs> get copyWith => _$Event_OutputsCopyWithImpl<Event_Outputs>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Outputs&&const DeepCollectionEquality().equals(other._outputs, _outputs));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_outputs));

@override
String toString() {
  return 'Event.outputs(outputs: $outputs)';
}


}

/// @nodoc
abstract mixin class $Event_OutputsCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_OutputsCopyWith(Event_Outputs value, $Res Function(Event_Outputs) _then) = _$Event_OutputsCopyWithImpl;
@useResult
$Res call({
 List<OutputInfo> outputs
});




}
/// @nodoc
class _$Event_OutputsCopyWithImpl<$Res>
    implements $Event_OutputsCopyWith<$Res> {
  _$Event_OutputsCopyWithImpl(this._self, this._then);

  final Event_Outputs _self;
  final $Res Function(Event_Outputs) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? outputs = null,}) {
  return _then(Event_Outputs(
outputs: null == outputs ? _self._outputs : outputs // ignore: cast_nullable_to_non_nullable
as List<OutputInfo>,
  ));
}


}

/// @nodoc


class Event_Shell extends Event {
  const Event_Shell({required this.action}): super._();
  

 final  ShellAction action;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_ShellCopyWith<Event_Shell> get copyWith => _$Event_ShellCopyWithImpl<Event_Shell>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Shell&&(identical(other.action, action) || other.action == action));
}


@override
int get hashCode => Object.hash(runtimeType,action);

@override
String toString() {
  return 'Event.shell(action: $action)';
}


}

/// @nodoc
abstract mixin class $Event_ShellCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_ShellCopyWith(Event_Shell value, $Res Function(Event_Shell) _then) = _$Event_ShellCopyWithImpl;
@useResult
$Res call({
 ShellAction action
});




}
/// @nodoc
class _$Event_ShellCopyWithImpl<$Res>
    implements $Event_ShellCopyWith<$Res> {
  _$Event_ShellCopyWithImpl(this._self, this._then);

  final Event_Shell _self;
  final $Res Function(Event_Shell) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? action = null,}) {
  return _then(Event_Shell(
action: null == action ? _self.action : action // ignore: cast_nullable_to_non_nullable
as ShellAction,
  ));
}


}

/// @nodoc


class Event_Locked extends Event {
  const Event_Locked({required this.locked}): super._();
  

 final  bool locked;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_LockedCopyWith<Event_Locked> get copyWith => _$Event_LockedCopyWithImpl<Event_Locked>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Locked&&(identical(other.locked, locked) || other.locked == locked));
}


@override
int get hashCode => Object.hash(runtimeType,locked);

@override
String toString() {
  return 'Event.locked(locked: $locked)';
}


}

/// @nodoc
abstract mixin class $Event_LockedCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_LockedCopyWith(Event_Locked value, $Res Function(Event_Locked) _then) = _$Event_LockedCopyWithImpl;
@useResult
$Res call({
 bool locked
});




}
/// @nodoc
class _$Event_LockedCopyWithImpl<$Res>
    implements $Event_LockedCopyWith<$Res> {
  _$Event_LockedCopyWithImpl(this._self, this._then);

  final Event_Locked _self;
  final $Res Function(Event_Locked) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? locked = null,}) {
  return _then(Event_Locked(
locked: null == locked ? _self.locked : locked // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Event_KeepAwake extends Event {
  const Event_KeepAwake({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_KeepAwakeCopyWith<Event_KeepAwake> get copyWith => _$Event_KeepAwakeCopyWithImpl<Event_KeepAwake>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_KeepAwake&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Event.keepAwake(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Event_KeepAwakeCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_KeepAwakeCopyWith(Event_KeepAwake value, $Res Function(Event_KeepAwake) _then) = _$Event_KeepAwakeCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Event_KeepAwakeCopyWithImpl<$Res>
    implements $Event_KeepAwakeCopyWith<$Res> {
  _$Event_KeepAwakeCopyWithImpl(this._self, this._then);

  final Event_KeepAwake _self;
  final $Res Function(Event_KeepAwake) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Event_KeepAwake(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Event_ConfigReloaded extends Event {
  const Event_ConfigReloaded(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_ConfigReloaded);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Event.configReloaded()';
}


}




/// @nodoc


class Event_DockLanded extends Event {
  const Event_DockLanded({required this.window, required this.ms}): super._();
  

 final  int window;
 final  int ms;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_DockLandedCopyWith<Event_DockLanded> get copyWith => _$Event_DockLandedCopyWithImpl<Event_DockLanded>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_DockLanded&&(identical(other.window, window) || other.window == window)&&(identical(other.ms, ms) || other.ms == ms));
}


@override
int get hashCode => Object.hash(runtimeType,window,ms);

@override
String toString() {
  return 'Event.dockLanded(window: $window, ms: $ms)';
}


}

/// @nodoc
abstract mixin class $Event_DockLandedCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_DockLandedCopyWith(Event_DockLanded value, $Res Function(Event_DockLanded) _then) = _$Event_DockLandedCopyWithImpl;
@useResult
$Res call({
 int window, int ms
});




}
/// @nodoc
class _$Event_DockLandedCopyWithImpl<$Res>
    implements $Event_DockLandedCopyWith<$Res> {
  _$Event_DockLandedCopyWithImpl(this._self, this._then);

  final Event_DockLanded _self;
  final $Res Function(Event_DockLanded) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = null,Object? ms = null,}) {
  return _then(Event_DockLanded(
window: null == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int,ms: null == ms ? _self.ms : ms // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Event_FocusAsk extends Event {
  const Event_FocusAsk({required this.window}): super._();
  

 final  int window;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_FocusAskCopyWith<Event_FocusAsk> get copyWith => _$Event_FocusAskCopyWithImpl<Event_FocusAsk>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_FocusAsk&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,window);

@override
String toString() {
  return 'Event.focusAsk(window: $window)';
}


}

/// @nodoc
abstract mixin class $Event_FocusAskCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_FocusAskCopyWith(Event_FocusAsk value, $Res Function(Event_FocusAsk) _then) = _$Event_FocusAskCopyWithImpl;
@useResult
$Res call({
 int window
});




}
/// @nodoc
class _$Event_FocusAskCopyWithImpl<$Res>
    implements $Event_FocusAskCopyWith<$Res> {
  _$Event_FocusAskCopyWithImpl(this._self, this._then);

  final Event_FocusAsk _self;
  final $Res Function(Event_FocusAsk) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = null,}) {
  return _then(Event_FocusAsk(
window: null == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Event_Backdrop extends Event {
  const Event_Backdrop({required final  List<ScreenBackdrop> screens}): _screens = screens,super._();
  

 final  List<ScreenBackdrop> _screens;
 List<ScreenBackdrop> get screens {
  if (_screens is EqualUnmodifiableListView) return _screens;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_screens);
}


/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_BackdropCopyWith<Event_Backdrop> get copyWith => _$Event_BackdropCopyWithImpl<Event_Backdrop>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Backdrop&&const DeepCollectionEquality().equals(other._screens, _screens));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_screens));

@override
String toString() {
  return 'Event.backdrop(screens: $screens)';
}


}

/// @nodoc
abstract mixin class $Event_BackdropCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_BackdropCopyWith(Event_Backdrop value, $Res Function(Event_Backdrop) _then) = _$Event_BackdropCopyWithImpl;
@useResult
$Res call({
 List<ScreenBackdrop> screens
});




}
/// @nodoc
class _$Event_BackdropCopyWithImpl<$Res>
    implements $Event_BackdropCopyWith<$Res> {
  _$Event_BackdropCopyWithImpl(this._self, this._then);

  final Event_Backdrop _self;
  final $Res Function(Event_Backdrop) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? screens = null,}) {
  return _then(Event_Backdrop(
screens: null == screens ? _self._screens : screens // ignore: cast_nullable_to_non_nullable
as List<ScreenBackdrop>,
  ));
}


}

/// @nodoc


class Event_IconsChanged extends Event {
  const Event_IconsChanged(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_IconsChanged);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Event.iconsChanged()';
}


}




/// @nodoc


class Event_Daemon extends Event {
  const Event_Daemon({required this.state}): super._();
  

 final  DaemonState state;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_DaemonCopyWith<Event_Daemon> get copyWith => _$Event_DaemonCopyWithImpl<Event_Daemon>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Daemon&&(identical(other.state, state) || other.state == state));
}


@override
int get hashCode => Object.hash(runtimeType,state);

@override
String toString() {
  return 'Event.daemon(state: $state)';
}


}

/// @nodoc
abstract mixin class $Event_DaemonCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_DaemonCopyWith(Event_Daemon value, $Res Function(Event_Daemon) _then) = _$Event_DaemonCopyWithImpl;
@useResult
$Res call({
 DaemonState state
});




}
/// @nodoc
class _$Event_DaemonCopyWithImpl<$Res>
    implements $Event_DaemonCopyWith<$Res> {
  _$Event_DaemonCopyWithImpl(this._self, this._then);

  final Event_Daemon _self;
  final $Res Function(Event_Daemon) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? state = null,}) {
  return _then(Event_Daemon(
state: null == state ? _self.state : state // ignore: cast_nullable_to_non_nullable
as DaemonState,
  ));
}


}

/// @nodoc


class Event_Notification extends Event {
  const Event_Notification({required this.notification}): super._();
  

 final  Notification notification;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_NotificationCopyWith<Event_Notification> get copyWith => _$Event_NotificationCopyWithImpl<Event_Notification>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Notification&&(identical(other.notification, notification) || other.notification == notification));
}


@override
int get hashCode => Object.hash(runtimeType,notification);

@override
String toString() {
  return 'Event.notification(notification: $notification)';
}


}

/// @nodoc
abstract mixin class $Event_NotificationCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_NotificationCopyWith(Event_Notification value, $Res Function(Event_Notification) _then) = _$Event_NotificationCopyWithImpl;
@useResult
$Res call({
 Notification notification
});




}
/// @nodoc
class _$Event_NotificationCopyWithImpl<$Res>
    implements $Event_NotificationCopyWith<$Res> {
  _$Event_NotificationCopyWithImpl(this._self, this._then);

  final Event_Notification _self;
  final $Res Function(Event_Notification) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? notification = null,}) {
  return _then(Event_Notification(
notification: null == notification ? _self.notification : notification // ignore: cast_nullable_to_non_nullable
as Notification,
  ));
}


}

/// @nodoc


class Event_NotificationClosed extends Event {
  const Event_NotificationClosed({required this.id}): super._();
  

 final  int id;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_NotificationClosedCopyWith<Event_NotificationClosed> get copyWith => _$Event_NotificationClosedCopyWithImpl<Event_NotificationClosed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_NotificationClosed&&(identical(other.id, id) || other.id == id));
}


@override
int get hashCode => Object.hash(runtimeType,id);

@override
String toString() {
  return 'Event.notificationClosed(id: $id)';
}


}

/// @nodoc
abstract mixin class $Event_NotificationClosedCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_NotificationClosedCopyWith(Event_NotificationClosed value, $Res Function(Event_NotificationClosed) _then) = _$Event_NotificationClosedCopyWithImpl;
@useResult
$Res call({
 int id
});




}
/// @nodoc
class _$Event_NotificationClosedCopyWithImpl<$Res>
    implements $Event_NotificationClosedCopyWith<$Res> {
  _$Event_NotificationClosedCopyWithImpl(this._self, this._then);

  final Event_NotificationClosed _self;
  final $Res Function(Event_NotificationClosed) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,}) {
  return _then(Event_NotificationClosed(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Event_Osd extends Event {
  const Event_Osd({required this.kind, required this.value, required this.muted, required this.label}): super._();
  

 final  OsdKind kind;
 final  int value;
 final  bool muted;
 final  String label;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_OsdCopyWith<Event_Osd> get copyWith => _$Event_OsdCopyWithImpl<Event_Osd>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_Osd&&(identical(other.kind, kind) || other.kind == kind)&&(identical(other.value, value) || other.value == value)&&(identical(other.muted, muted) || other.muted == muted)&&(identical(other.label, label) || other.label == label));
}


@override
int get hashCode => Object.hash(runtimeType,kind,value,muted,label);

@override
String toString() {
  return 'Event.osd(kind: $kind, value: $value, muted: $muted, label: $label)';
}


}

/// @nodoc
abstract mixin class $Event_OsdCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_OsdCopyWith(Event_Osd value, $Res Function(Event_Osd) _then) = _$Event_OsdCopyWithImpl;
@useResult
$Res call({
 OsdKind kind, int value, bool muted, String label
});




}
/// @nodoc
class _$Event_OsdCopyWithImpl<$Res>
    implements $Event_OsdCopyWith<$Res> {
  _$Event_OsdCopyWithImpl(this._self, this._then);

  final Event_Osd _self;
  final $Res Function(Event_Osd) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? kind = null,Object? value = null,Object? muted = null,Object? label = null,}) {
  return _then(Event_Osd(
kind: null == kind ? _self.kind : kind // ignore: cast_nullable_to_non_nullable
as OsdKind,value: null == value ? _self.value : value // ignore: cast_nullable_to_non_nullable
as int,muted: null == muted ? _self.muted : muted // ignore: cast_nullable_to_non_nullable
as bool,label: null == label ? _self.label : label // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Event_WallpaperChanged extends Event {
  const Event_WallpaperChanged({required this.path, this.palette}): super._();
  

 final  String path;
 final  WallpaperPalette? palette;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Event_WallpaperChangedCopyWith<Event_WallpaperChanged> get copyWith => _$Event_WallpaperChangedCopyWithImpl<Event_WallpaperChanged>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Event_WallpaperChanged&&(identical(other.path, path) || other.path == path)&&(identical(other.palette, palette) || other.palette == palette));
}


@override
int get hashCode => Object.hash(runtimeType,path,palette);

@override
String toString() {
  return 'Event.wallpaperChanged(path: $path, palette: $palette)';
}


}

/// @nodoc
abstract mixin class $Event_WallpaperChangedCopyWith<$Res> implements $EventCopyWith<$Res> {
  factory $Event_WallpaperChangedCopyWith(Event_WallpaperChanged value, $Res Function(Event_WallpaperChanged) _then) = _$Event_WallpaperChangedCopyWithImpl;
@useResult
$Res call({
 String path, WallpaperPalette? palette
});




}
/// @nodoc
class _$Event_WallpaperChangedCopyWithImpl<$Res>
    implements $Event_WallpaperChangedCopyWith<$Res> {
  _$Event_WallpaperChangedCopyWithImpl(this._self, this._then);

  final Event_WallpaperChanged _self;
  final $Res Function(Event_WallpaperChanged) _then;

/// Create a copy of Event
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? path = null,Object? palette = freezed,}) {
  return _then(Event_WallpaperChanged(
path: null == path ? _self.path : path // ignore: cast_nullable_to_non_nullable
as String,palette: freezed == palette ? _self.palette : palette // ignore: cast_nullable_to_non_nullable
as WallpaperPalette?,
  ));
}


}

/// @nodoc
mixin _$Reply {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply()';
}


}

/// @nodoc
class $ReplyCopyWith<$Res>  {
$ReplyCopyWith(Reply _, $Res Function(Reply) __);
}


/// Adds pattern-matching-related methods to [Reply].
extension ReplyPatterns on Reply {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Reply_Ok value)?  ok,TResult Function( Reply_Wallpapers value)?  wallpapers,TResult Function( Reply_Wallpaper value)?  wallpaper,TResult Function( Reply_Palette value)?  palette,TResult Function( Reply_Online value)?  online,TResult Function( Reply_Path value)?  path,TResult Function( Reply_Comp value)?  comp,TResult Function( Reply_Daemon value)?  daemon,TResult Function( Reply_FocusRecord value)?  focusRecord,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Reply_Ok() when ok != null:
return ok(_that);case Reply_Wallpapers() when wallpapers != null:
return wallpapers(_that);case Reply_Wallpaper() when wallpaper != null:
return wallpaper(_that);case Reply_Palette() when palette != null:
return palette(_that);case Reply_Online() when online != null:
return online(_that);case Reply_Path() when path != null:
return path(_that);case Reply_Comp() when comp != null:
return comp(_that);case Reply_Daemon() when daemon != null:
return daemon(_that);case Reply_FocusRecord() when focusRecord != null:
return focusRecord(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Reply_Ok value)  ok,required TResult Function( Reply_Wallpapers value)  wallpapers,required TResult Function( Reply_Wallpaper value)  wallpaper,required TResult Function( Reply_Palette value)  palette,required TResult Function( Reply_Online value)  online,required TResult Function( Reply_Path value)  path,required TResult Function( Reply_Comp value)  comp,required TResult Function( Reply_Daemon value)  daemon,required TResult Function( Reply_FocusRecord value)  focusRecord,}){
final _that = this;
switch (_that) {
case Reply_Ok():
return ok(_that);case Reply_Wallpapers():
return wallpapers(_that);case Reply_Wallpaper():
return wallpaper(_that);case Reply_Palette():
return palette(_that);case Reply_Online():
return online(_that);case Reply_Path():
return path(_that);case Reply_Comp():
return comp(_that);case Reply_Daemon():
return daemon(_that);case Reply_FocusRecord():
return focusRecord(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Reply_Ok value)?  ok,TResult? Function( Reply_Wallpapers value)?  wallpapers,TResult? Function( Reply_Wallpaper value)?  wallpaper,TResult? Function( Reply_Palette value)?  palette,TResult? Function( Reply_Online value)?  online,TResult? Function( Reply_Path value)?  path,TResult? Function( Reply_Comp value)?  comp,TResult? Function( Reply_Daemon value)?  daemon,TResult? Function( Reply_FocusRecord value)?  focusRecord,}){
final _that = this;
switch (_that) {
case Reply_Ok() when ok != null:
return ok(_that);case Reply_Wallpapers() when wallpapers != null:
return wallpapers(_that);case Reply_Wallpaper() when wallpaper != null:
return wallpaper(_that);case Reply_Palette() when palette != null:
return palette(_that);case Reply_Online() when online != null:
return online(_that);case Reply_Path() when path != null:
return path(_that);case Reply_Comp() when comp != null:
return comp(_that);case Reply_Daemon() when daemon != null:
return daemon(_that);case Reply_FocusRecord() when focusRecord != null:
return focusRecord(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  ok,TResult Function( List<WallpaperItem> field0)?  wallpapers,TResult Function( WallpaperInfo field0)?  wallpaper,TResult Function( WallpaperPalette field0)?  palette,TResult Function( List<OnlineItem> field0)?  online,TResult Function( String field0)?  path,TResult Function( CompState field0)?  comp,TResult Function( DaemonState field0)?  daemon,TResult Function( FocusTotals field0)?  focusRecord,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Reply_Ok() when ok != null:
return ok();case Reply_Wallpapers() when wallpapers != null:
return wallpapers(_that.field0);case Reply_Wallpaper() when wallpaper != null:
return wallpaper(_that.field0);case Reply_Palette() when palette != null:
return palette(_that.field0);case Reply_Online() when online != null:
return online(_that.field0);case Reply_Path() when path != null:
return path(_that.field0);case Reply_Comp() when comp != null:
return comp(_that.field0);case Reply_Daemon() when daemon != null:
return daemon(_that.field0);case Reply_FocusRecord() when focusRecord != null:
return focusRecord(_that.field0);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  ok,required TResult Function( List<WallpaperItem> field0)  wallpapers,required TResult Function( WallpaperInfo field0)  wallpaper,required TResult Function( WallpaperPalette field0)  palette,required TResult Function( List<OnlineItem> field0)  online,required TResult Function( String field0)  path,required TResult Function( CompState field0)  comp,required TResult Function( DaemonState field0)  daemon,required TResult Function( FocusTotals field0)  focusRecord,}) {final _that = this;
switch (_that) {
case Reply_Ok():
return ok();case Reply_Wallpapers():
return wallpapers(_that.field0);case Reply_Wallpaper():
return wallpaper(_that.field0);case Reply_Palette():
return palette(_that.field0);case Reply_Online():
return online(_that.field0);case Reply_Path():
return path(_that.field0);case Reply_Comp():
return comp(_that.field0);case Reply_Daemon():
return daemon(_that.field0);case Reply_FocusRecord():
return focusRecord(_that.field0);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  ok,TResult? Function( List<WallpaperItem> field0)?  wallpapers,TResult? Function( WallpaperInfo field0)?  wallpaper,TResult? Function( WallpaperPalette field0)?  palette,TResult? Function( List<OnlineItem> field0)?  online,TResult? Function( String field0)?  path,TResult? Function( CompState field0)?  comp,TResult? Function( DaemonState field0)?  daemon,TResult? Function( FocusTotals field0)?  focusRecord,}) {final _that = this;
switch (_that) {
case Reply_Ok() when ok != null:
return ok();case Reply_Wallpapers() when wallpapers != null:
return wallpapers(_that.field0);case Reply_Wallpaper() when wallpaper != null:
return wallpaper(_that.field0);case Reply_Palette() when palette != null:
return palette(_that.field0);case Reply_Online() when online != null:
return online(_that.field0);case Reply_Path() when path != null:
return path(_that.field0);case Reply_Comp() when comp != null:
return comp(_that.field0);case Reply_Daemon() when daemon != null:
return daemon(_that.field0);case Reply_FocusRecord() when focusRecord != null:
return focusRecord(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class Reply_Ok extends Reply {
  const Reply_Ok(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Ok);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Reply.ok()';
}


}




/// @nodoc


class Reply_Wallpapers extends Reply {
  const Reply_Wallpapers(final  List<WallpaperItem> field0): _field0 = field0,super._();
  

 final  List<WallpaperItem> _field0;
 List<WallpaperItem> get field0 {
  if (_field0 is EqualUnmodifiableListView) return _field0;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_field0);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_WallpapersCopyWith<Reply_Wallpapers> get copyWith => _$Reply_WallpapersCopyWithImpl<Reply_Wallpapers>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Wallpapers&&const DeepCollectionEquality().equals(other._field0, _field0));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_field0));

@override
String toString() {
  return 'Reply.wallpapers(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_WallpapersCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_WallpapersCopyWith(Reply_Wallpapers value, $Res Function(Reply_Wallpapers) _then) = _$Reply_WallpapersCopyWithImpl;
@useResult
$Res call({
 List<WallpaperItem> field0
});




}
/// @nodoc
class _$Reply_WallpapersCopyWithImpl<$Res>
    implements $Reply_WallpapersCopyWith<$Res> {
  _$Reply_WallpapersCopyWithImpl(this._self, this._then);

  final Reply_Wallpapers _self;
  final $Res Function(Reply_Wallpapers) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Wallpapers(
null == field0 ? _self._field0 : field0 // ignore: cast_nullable_to_non_nullable
as List<WallpaperItem>,
  ));
}


}

/// @nodoc


class Reply_Wallpaper extends Reply {
  const Reply_Wallpaper(this.field0): super._();
  

 final  WallpaperInfo field0;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_WallpaperCopyWith<Reply_Wallpaper> get copyWith => _$Reply_WallpaperCopyWithImpl<Reply_Wallpaper>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Wallpaper&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'Reply.wallpaper(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_WallpaperCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_WallpaperCopyWith(Reply_Wallpaper value, $Res Function(Reply_Wallpaper) _then) = _$Reply_WallpaperCopyWithImpl;
@useResult
$Res call({
 WallpaperInfo field0
});




}
/// @nodoc
class _$Reply_WallpaperCopyWithImpl<$Res>
    implements $Reply_WallpaperCopyWith<$Res> {
  _$Reply_WallpaperCopyWithImpl(this._self, this._then);

  final Reply_Wallpaper _self;
  final $Res Function(Reply_Wallpaper) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Wallpaper(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as WallpaperInfo,
  ));
}


}

/// @nodoc


class Reply_Palette extends Reply {
  const Reply_Palette(this.field0): super._();
  

 final  WallpaperPalette field0;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_PaletteCopyWith<Reply_Palette> get copyWith => _$Reply_PaletteCopyWithImpl<Reply_Palette>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Palette&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'Reply.palette(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_PaletteCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_PaletteCopyWith(Reply_Palette value, $Res Function(Reply_Palette) _then) = _$Reply_PaletteCopyWithImpl;
@useResult
$Res call({
 WallpaperPalette field0
});




}
/// @nodoc
class _$Reply_PaletteCopyWithImpl<$Res>
    implements $Reply_PaletteCopyWith<$Res> {
  _$Reply_PaletteCopyWithImpl(this._self, this._then);

  final Reply_Palette _self;
  final $Res Function(Reply_Palette) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Palette(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as WallpaperPalette,
  ));
}


}

/// @nodoc


class Reply_Online extends Reply {
  const Reply_Online(final  List<OnlineItem> field0): _field0 = field0,super._();
  

 final  List<OnlineItem> _field0;
 List<OnlineItem> get field0 {
  if (_field0 is EqualUnmodifiableListView) return _field0;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_field0);
}


/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_OnlineCopyWith<Reply_Online> get copyWith => _$Reply_OnlineCopyWithImpl<Reply_Online>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Online&&const DeepCollectionEquality().equals(other._field0, _field0));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_field0));

@override
String toString() {
  return 'Reply.online(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_OnlineCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_OnlineCopyWith(Reply_Online value, $Res Function(Reply_Online) _then) = _$Reply_OnlineCopyWithImpl;
@useResult
$Res call({
 List<OnlineItem> field0
});




}
/// @nodoc
class _$Reply_OnlineCopyWithImpl<$Res>
    implements $Reply_OnlineCopyWith<$Res> {
  _$Reply_OnlineCopyWithImpl(this._self, this._then);

  final Reply_Online _self;
  final $Res Function(Reply_Online) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Online(
null == field0 ? _self._field0 : field0 // ignore: cast_nullable_to_non_nullable
as List<OnlineItem>,
  ));
}


}

/// @nodoc


class Reply_Path extends Reply {
  const Reply_Path(this.field0): super._();
  

 final  String field0;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_PathCopyWith<Reply_Path> get copyWith => _$Reply_PathCopyWithImpl<Reply_Path>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Path&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'Reply.path(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_PathCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_PathCopyWith(Reply_Path value, $Res Function(Reply_Path) _then) = _$Reply_PathCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$Reply_PathCopyWithImpl<$Res>
    implements $Reply_PathCopyWith<$Res> {
  _$Reply_PathCopyWithImpl(this._self, this._then);

  final Reply_Path _self;
  final $Res Function(Reply_Path) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Path(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Reply_Comp extends Reply {
  const Reply_Comp(this.field0): super._();
  

 final  CompState field0;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_CompCopyWith<Reply_Comp> get copyWith => _$Reply_CompCopyWithImpl<Reply_Comp>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Comp&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'Reply.comp(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_CompCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_CompCopyWith(Reply_Comp value, $Res Function(Reply_Comp) _then) = _$Reply_CompCopyWithImpl;
@useResult
$Res call({
 CompState field0
});




}
/// @nodoc
class _$Reply_CompCopyWithImpl<$Res>
    implements $Reply_CompCopyWith<$Res> {
  _$Reply_CompCopyWithImpl(this._self, this._then);

  final Reply_Comp _self;
  final $Res Function(Reply_Comp) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Comp(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as CompState,
  ));
}


}

/// @nodoc


class Reply_Daemon extends Reply {
  const Reply_Daemon(this.field0): super._();
  

 final  DaemonState field0;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_DaemonCopyWith<Reply_Daemon> get copyWith => _$Reply_DaemonCopyWithImpl<Reply_Daemon>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_Daemon&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'Reply.daemon(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_DaemonCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_DaemonCopyWith(Reply_Daemon value, $Res Function(Reply_Daemon) _then) = _$Reply_DaemonCopyWithImpl;
@useResult
$Res call({
 DaemonState field0
});




}
/// @nodoc
class _$Reply_DaemonCopyWithImpl<$Res>
    implements $Reply_DaemonCopyWith<$Res> {
  _$Reply_DaemonCopyWithImpl(this._self, this._then);

  final Reply_Daemon _self;
  final $Res Function(Reply_Daemon) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_Daemon(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as DaemonState,
  ));
}


}

/// @nodoc


class Reply_FocusRecord extends Reply {
  const Reply_FocusRecord(this.field0): super._();
  

 final  FocusTotals field0;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Reply_FocusRecordCopyWith<Reply_FocusRecord> get copyWith => _$Reply_FocusRecordCopyWithImpl<Reply_FocusRecord>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Reply_FocusRecord&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'Reply.focusRecord(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $Reply_FocusRecordCopyWith<$Res> implements $ReplyCopyWith<$Res> {
  factory $Reply_FocusRecordCopyWith(Reply_FocusRecord value, $Res Function(Reply_FocusRecord) _then) = _$Reply_FocusRecordCopyWithImpl;
@useResult
$Res call({
 FocusTotals field0
});




}
/// @nodoc
class _$Reply_FocusRecordCopyWithImpl<$Res>
    implements $Reply_FocusRecordCopyWith<$Res> {
  _$Reply_FocusRecordCopyWithImpl(this._self, this._then);

  final Reply_FocusRecord _self;
  final $Res Function(Reply_FocusRecord) _then;

/// Create a copy of Reply
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(Reply_FocusRecord(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as FocusTotals,
  ));
}


}

/// @nodoc
mixin _$Request {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request()';
}


}

/// @nodoc
class $RequestCopyWith<$Res>  {
$RequestCopyWith(Request _, $Res Function(Request) __);
}


/// Adds pattern-matching-related methods to [Request].
extension RequestPatterns on Request {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( Request_CompState value)?  compState,TResult Function( Request_SwitchWorkspace value)?  switchWorkspace,TResult Function( Request_CycleWorkspace value)?  cycleWorkspace,TResult Function( Request_MoveToWorkspace value)?  moveToWorkspace,TResult Function( Request_FocusWindow value)?  focusWindow,TResult Function( Request_CloseWindow value)?  closeWindow,TResult Function( Request_MinimizeWindow value)?  minimizeWindow,TResult Function( Request_ToggleMaximize value)?  toggleMaximize,TResult Function( Request_ToggleFullscreen value)?  toggleFullscreen,TResult Function( Request_Snap value)?  snap,TResult Function( Request_ToggleTiling value)?  toggleTiling,TResult Function( Request_Launch value)?  launch,TResult Function( Request_Screenshot value)?  screenshot,TResult Function( Request_SetWallpaper value)?  setWallpaper,TResult Function( Request_WindowSwitcher value)?  windowSwitcher,TResult Function( Request_Lock value)?  lock,TResult Function( Request_DockTargets value)?  dockTargets,TResult Function( Request_Panes value)?  panes,TResult Function( Request_Lid value)?  lid,TResult Function( Request_OnBattery value)?  onBattery,TResult Function( Request_SetKeepAwake value)?  setKeepAwake,TResult Function( Request_ReloadConfig value)?  reloadConfig,TResult Function( Request_Quit value)?  quit,TResult Function( Request_TestPointer value)?  testPointer,TResult Function( Request_TestButton value)?  testButton,TResult Function( Request_TestKey value)?  testKey,TResult Function( Request_TestOutputSize value)?  testOutputSize,TResult Function( Request_DaemonState value)?  daemonState,TResult Function( Request_SetVolume value)?  setVolume,TResult Function( Request_SetMuted value)?  setMuted,TResult Function( Request_ChangeVolume value)?  changeVolume,TResult Function( Request_ToggleMute value)?  toggleMute,TResult Function( Request_ToggleMicMute value)?  toggleMicMute,TResult Function( Request_ChangeBrightness value)?  changeBrightness,TResult Function( Request_SetMicMuted value)?  setMicMuted,TResult Function( Request_SetDefaultSink value)?  setDefaultSink,TResult Function( Request_SetBrightness value)?  setBrightness,TResult Function( Request_SetPowerProfile value)?  setPowerProfile,TResult Function( Request_SetThermalProfile value)?  setThermalProfile,TResult Function( Request_SetWifi value)?  setWifi,TResult Function( Request_WifiConnect value)?  wifiConnect,TResult Function( Request_WifiScan value)?  wifiScan,TResult Function( Request_SetBluetooth value)?  setBluetooth,TResult Function( Request_BluetoothConnect value)?  bluetoothConnect,TResult Function( Request_BluetoothScan value)?  bluetoothScan,TResult Function( Request_BluetoothPair value)?  bluetoothPair,TResult Function( Request_BluetoothForget value)?  bluetoothForget,TResult Function( Request_BluetoothTrust value)?  bluetoothTrust,TResult Function( Request_BluetoothDiscoverable value)?  bluetoothDiscoverable,TResult Function( Request_BluetoothRename value)?  bluetoothRename,TResult Function( Request_SetDnd value)?  setDnd,TResult Function( Request_SetFocus value)?  setFocus,TResult Function( Request_FocusRecord value)?  focusRecord,TResult Function( Request_FocusGate value)?  focusGate,TResult Function( Request_FocusAnswer value)?  focusAnswer,TResult Function( Request_FocusClearRecord value)?  focusClearRecord,TResult Function( Request_SetDark value)?  setDark,TResult Function( Request_PlaySound value)?  playSound,TResult Function( Request_Media value)?  media,TResult Function( Request_NotificationDismiss value)?  notificationDismiss,TResult Function( Request_NotificationAction value)?  notificationAction,TResult Function( Request_NotificationClearAll value)?  notificationClearAll,TResult Function( Request_Power value)?  power,TResult Function( Request_WallpaperSet value)?  wallpaperSet,TResult Function( Request_WallpaperNext value)?  wallpaperNext,TResult Function( Request_WallpaperPrev value)?  wallpaperPrev,TResult Function( Request_WallpaperList value)?  wallpaperList,TResult Function( Request_WallpaperCurrent value)?  wallpaperCurrent,TResult Function( Request_WallpaperFavourite value)?  wallpaperFavourite,TResult Function( Request_WallpaperPalette value)?  wallpaperPalette,TResult Function( Request_WallpaperSearch value)?  wallpaperSearch,TResult Function( Request_WallpaperDownload value)?  wallpaperDownload,required TResult orElse(),}){
final _that = this;
switch (_that) {
case Request_CompState() when compState != null:
return compState(_that);case Request_SwitchWorkspace() when switchWorkspace != null:
return switchWorkspace(_that);case Request_CycleWorkspace() when cycleWorkspace != null:
return cycleWorkspace(_that);case Request_MoveToWorkspace() when moveToWorkspace != null:
return moveToWorkspace(_that);case Request_FocusWindow() when focusWindow != null:
return focusWindow(_that);case Request_CloseWindow() when closeWindow != null:
return closeWindow(_that);case Request_MinimizeWindow() when minimizeWindow != null:
return minimizeWindow(_that);case Request_ToggleMaximize() when toggleMaximize != null:
return toggleMaximize(_that);case Request_ToggleFullscreen() when toggleFullscreen != null:
return toggleFullscreen(_that);case Request_Snap() when snap != null:
return snap(_that);case Request_ToggleTiling() when toggleTiling != null:
return toggleTiling(_that);case Request_Launch() when launch != null:
return launch(_that);case Request_Screenshot() when screenshot != null:
return screenshot(_that);case Request_SetWallpaper() when setWallpaper != null:
return setWallpaper(_that);case Request_WindowSwitcher() when windowSwitcher != null:
return windowSwitcher(_that);case Request_Lock() when lock != null:
return lock(_that);case Request_DockTargets() when dockTargets != null:
return dockTargets(_that);case Request_Panes() when panes != null:
return panes(_that);case Request_Lid() when lid != null:
return lid(_that);case Request_OnBattery() when onBattery != null:
return onBattery(_that);case Request_SetKeepAwake() when setKeepAwake != null:
return setKeepAwake(_that);case Request_ReloadConfig() when reloadConfig != null:
return reloadConfig(_that);case Request_Quit() when quit != null:
return quit(_that);case Request_TestPointer() when testPointer != null:
return testPointer(_that);case Request_TestButton() when testButton != null:
return testButton(_that);case Request_TestKey() when testKey != null:
return testKey(_that);case Request_TestOutputSize() when testOutputSize != null:
return testOutputSize(_that);case Request_DaemonState() when daemonState != null:
return daemonState(_that);case Request_SetVolume() when setVolume != null:
return setVolume(_that);case Request_SetMuted() when setMuted != null:
return setMuted(_that);case Request_ChangeVolume() when changeVolume != null:
return changeVolume(_that);case Request_ToggleMute() when toggleMute != null:
return toggleMute(_that);case Request_ToggleMicMute() when toggleMicMute != null:
return toggleMicMute(_that);case Request_ChangeBrightness() when changeBrightness != null:
return changeBrightness(_that);case Request_SetMicMuted() when setMicMuted != null:
return setMicMuted(_that);case Request_SetDefaultSink() when setDefaultSink != null:
return setDefaultSink(_that);case Request_SetBrightness() when setBrightness != null:
return setBrightness(_that);case Request_SetPowerProfile() when setPowerProfile != null:
return setPowerProfile(_that);case Request_SetThermalProfile() when setThermalProfile != null:
return setThermalProfile(_that);case Request_SetWifi() when setWifi != null:
return setWifi(_that);case Request_WifiConnect() when wifiConnect != null:
return wifiConnect(_that);case Request_WifiScan() when wifiScan != null:
return wifiScan(_that);case Request_SetBluetooth() when setBluetooth != null:
return setBluetooth(_that);case Request_BluetoothConnect() when bluetoothConnect != null:
return bluetoothConnect(_that);case Request_BluetoothScan() when bluetoothScan != null:
return bluetoothScan(_that);case Request_BluetoothPair() when bluetoothPair != null:
return bluetoothPair(_that);case Request_BluetoothForget() when bluetoothForget != null:
return bluetoothForget(_that);case Request_BluetoothTrust() when bluetoothTrust != null:
return bluetoothTrust(_that);case Request_BluetoothDiscoverable() when bluetoothDiscoverable != null:
return bluetoothDiscoverable(_that);case Request_BluetoothRename() when bluetoothRename != null:
return bluetoothRename(_that);case Request_SetDnd() when setDnd != null:
return setDnd(_that);case Request_SetFocus() when setFocus != null:
return setFocus(_that);case Request_FocusRecord() when focusRecord != null:
return focusRecord(_that);case Request_FocusGate() when focusGate != null:
return focusGate(_that);case Request_FocusAnswer() when focusAnswer != null:
return focusAnswer(_that);case Request_FocusClearRecord() when focusClearRecord != null:
return focusClearRecord(_that);case Request_SetDark() when setDark != null:
return setDark(_that);case Request_PlaySound() when playSound != null:
return playSound(_that);case Request_Media() when media != null:
return media(_that);case Request_NotificationDismiss() when notificationDismiss != null:
return notificationDismiss(_that);case Request_NotificationAction() when notificationAction != null:
return notificationAction(_that);case Request_NotificationClearAll() when notificationClearAll != null:
return notificationClearAll(_that);case Request_Power() when power != null:
return power(_that);case Request_WallpaperSet() when wallpaperSet != null:
return wallpaperSet(_that);case Request_WallpaperNext() when wallpaperNext != null:
return wallpaperNext(_that);case Request_WallpaperPrev() when wallpaperPrev != null:
return wallpaperPrev(_that);case Request_WallpaperList() when wallpaperList != null:
return wallpaperList(_that);case Request_WallpaperCurrent() when wallpaperCurrent != null:
return wallpaperCurrent(_that);case Request_WallpaperFavourite() when wallpaperFavourite != null:
return wallpaperFavourite(_that);case Request_WallpaperPalette() when wallpaperPalette != null:
return wallpaperPalette(_that);case Request_WallpaperSearch() when wallpaperSearch != null:
return wallpaperSearch(_that);case Request_WallpaperDownload() when wallpaperDownload != null:
return wallpaperDownload(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( Request_CompState value)  compState,required TResult Function( Request_SwitchWorkspace value)  switchWorkspace,required TResult Function( Request_CycleWorkspace value)  cycleWorkspace,required TResult Function( Request_MoveToWorkspace value)  moveToWorkspace,required TResult Function( Request_FocusWindow value)  focusWindow,required TResult Function( Request_CloseWindow value)  closeWindow,required TResult Function( Request_MinimizeWindow value)  minimizeWindow,required TResult Function( Request_ToggleMaximize value)  toggleMaximize,required TResult Function( Request_ToggleFullscreen value)  toggleFullscreen,required TResult Function( Request_Snap value)  snap,required TResult Function( Request_ToggleTiling value)  toggleTiling,required TResult Function( Request_Launch value)  launch,required TResult Function( Request_Screenshot value)  screenshot,required TResult Function( Request_SetWallpaper value)  setWallpaper,required TResult Function( Request_WindowSwitcher value)  windowSwitcher,required TResult Function( Request_Lock value)  lock,required TResult Function( Request_DockTargets value)  dockTargets,required TResult Function( Request_Panes value)  panes,required TResult Function( Request_Lid value)  lid,required TResult Function( Request_OnBattery value)  onBattery,required TResult Function( Request_SetKeepAwake value)  setKeepAwake,required TResult Function( Request_ReloadConfig value)  reloadConfig,required TResult Function( Request_Quit value)  quit,required TResult Function( Request_TestPointer value)  testPointer,required TResult Function( Request_TestButton value)  testButton,required TResult Function( Request_TestKey value)  testKey,required TResult Function( Request_TestOutputSize value)  testOutputSize,required TResult Function( Request_DaemonState value)  daemonState,required TResult Function( Request_SetVolume value)  setVolume,required TResult Function( Request_SetMuted value)  setMuted,required TResult Function( Request_ChangeVolume value)  changeVolume,required TResult Function( Request_ToggleMute value)  toggleMute,required TResult Function( Request_ToggleMicMute value)  toggleMicMute,required TResult Function( Request_ChangeBrightness value)  changeBrightness,required TResult Function( Request_SetMicMuted value)  setMicMuted,required TResult Function( Request_SetDefaultSink value)  setDefaultSink,required TResult Function( Request_SetBrightness value)  setBrightness,required TResult Function( Request_SetPowerProfile value)  setPowerProfile,required TResult Function( Request_SetThermalProfile value)  setThermalProfile,required TResult Function( Request_SetWifi value)  setWifi,required TResult Function( Request_WifiConnect value)  wifiConnect,required TResult Function( Request_WifiScan value)  wifiScan,required TResult Function( Request_SetBluetooth value)  setBluetooth,required TResult Function( Request_BluetoothConnect value)  bluetoothConnect,required TResult Function( Request_BluetoothScan value)  bluetoothScan,required TResult Function( Request_BluetoothPair value)  bluetoothPair,required TResult Function( Request_BluetoothForget value)  bluetoothForget,required TResult Function( Request_BluetoothTrust value)  bluetoothTrust,required TResult Function( Request_BluetoothDiscoverable value)  bluetoothDiscoverable,required TResult Function( Request_BluetoothRename value)  bluetoothRename,required TResult Function( Request_SetDnd value)  setDnd,required TResult Function( Request_SetFocus value)  setFocus,required TResult Function( Request_FocusRecord value)  focusRecord,required TResult Function( Request_FocusGate value)  focusGate,required TResult Function( Request_FocusAnswer value)  focusAnswer,required TResult Function( Request_FocusClearRecord value)  focusClearRecord,required TResult Function( Request_SetDark value)  setDark,required TResult Function( Request_PlaySound value)  playSound,required TResult Function( Request_Media value)  media,required TResult Function( Request_NotificationDismiss value)  notificationDismiss,required TResult Function( Request_NotificationAction value)  notificationAction,required TResult Function( Request_NotificationClearAll value)  notificationClearAll,required TResult Function( Request_Power value)  power,required TResult Function( Request_WallpaperSet value)  wallpaperSet,required TResult Function( Request_WallpaperNext value)  wallpaperNext,required TResult Function( Request_WallpaperPrev value)  wallpaperPrev,required TResult Function( Request_WallpaperList value)  wallpaperList,required TResult Function( Request_WallpaperCurrent value)  wallpaperCurrent,required TResult Function( Request_WallpaperFavourite value)  wallpaperFavourite,required TResult Function( Request_WallpaperPalette value)  wallpaperPalette,required TResult Function( Request_WallpaperSearch value)  wallpaperSearch,required TResult Function( Request_WallpaperDownload value)  wallpaperDownload,}){
final _that = this;
switch (_that) {
case Request_CompState():
return compState(_that);case Request_SwitchWorkspace():
return switchWorkspace(_that);case Request_CycleWorkspace():
return cycleWorkspace(_that);case Request_MoveToWorkspace():
return moveToWorkspace(_that);case Request_FocusWindow():
return focusWindow(_that);case Request_CloseWindow():
return closeWindow(_that);case Request_MinimizeWindow():
return minimizeWindow(_that);case Request_ToggleMaximize():
return toggleMaximize(_that);case Request_ToggleFullscreen():
return toggleFullscreen(_that);case Request_Snap():
return snap(_that);case Request_ToggleTiling():
return toggleTiling(_that);case Request_Launch():
return launch(_that);case Request_Screenshot():
return screenshot(_that);case Request_SetWallpaper():
return setWallpaper(_that);case Request_WindowSwitcher():
return windowSwitcher(_that);case Request_Lock():
return lock(_that);case Request_DockTargets():
return dockTargets(_that);case Request_Panes():
return panes(_that);case Request_Lid():
return lid(_that);case Request_OnBattery():
return onBattery(_that);case Request_SetKeepAwake():
return setKeepAwake(_that);case Request_ReloadConfig():
return reloadConfig(_that);case Request_Quit():
return quit(_that);case Request_TestPointer():
return testPointer(_that);case Request_TestButton():
return testButton(_that);case Request_TestKey():
return testKey(_that);case Request_TestOutputSize():
return testOutputSize(_that);case Request_DaemonState():
return daemonState(_that);case Request_SetVolume():
return setVolume(_that);case Request_SetMuted():
return setMuted(_that);case Request_ChangeVolume():
return changeVolume(_that);case Request_ToggleMute():
return toggleMute(_that);case Request_ToggleMicMute():
return toggleMicMute(_that);case Request_ChangeBrightness():
return changeBrightness(_that);case Request_SetMicMuted():
return setMicMuted(_that);case Request_SetDefaultSink():
return setDefaultSink(_that);case Request_SetBrightness():
return setBrightness(_that);case Request_SetPowerProfile():
return setPowerProfile(_that);case Request_SetThermalProfile():
return setThermalProfile(_that);case Request_SetWifi():
return setWifi(_that);case Request_WifiConnect():
return wifiConnect(_that);case Request_WifiScan():
return wifiScan(_that);case Request_SetBluetooth():
return setBluetooth(_that);case Request_BluetoothConnect():
return bluetoothConnect(_that);case Request_BluetoothScan():
return bluetoothScan(_that);case Request_BluetoothPair():
return bluetoothPair(_that);case Request_BluetoothForget():
return bluetoothForget(_that);case Request_BluetoothTrust():
return bluetoothTrust(_that);case Request_BluetoothDiscoverable():
return bluetoothDiscoverable(_that);case Request_BluetoothRename():
return bluetoothRename(_that);case Request_SetDnd():
return setDnd(_that);case Request_SetFocus():
return setFocus(_that);case Request_FocusRecord():
return focusRecord(_that);case Request_FocusGate():
return focusGate(_that);case Request_FocusAnswer():
return focusAnswer(_that);case Request_FocusClearRecord():
return focusClearRecord(_that);case Request_SetDark():
return setDark(_that);case Request_PlaySound():
return playSound(_that);case Request_Media():
return media(_that);case Request_NotificationDismiss():
return notificationDismiss(_that);case Request_NotificationAction():
return notificationAction(_that);case Request_NotificationClearAll():
return notificationClearAll(_that);case Request_Power():
return power(_that);case Request_WallpaperSet():
return wallpaperSet(_that);case Request_WallpaperNext():
return wallpaperNext(_that);case Request_WallpaperPrev():
return wallpaperPrev(_that);case Request_WallpaperList():
return wallpaperList(_that);case Request_WallpaperCurrent():
return wallpaperCurrent(_that);case Request_WallpaperFavourite():
return wallpaperFavourite(_that);case Request_WallpaperPalette():
return wallpaperPalette(_that);case Request_WallpaperSearch():
return wallpaperSearch(_that);case Request_WallpaperDownload():
return wallpaperDownload(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( Request_CompState value)?  compState,TResult? Function( Request_SwitchWorkspace value)?  switchWorkspace,TResult? Function( Request_CycleWorkspace value)?  cycleWorkspace,TResult? Function( Request_MoveToWorkspace value)?  moveToWorkspace,TResult? Function( Request_FocusWindow value)?  focusWindow,TResult? Function( Request_CloseWindow value)?  closeWindow,TResult? Function( Request_MinimizeWindow value)?  minimizeWindow,TResult? Function( Request_ToggleMaximize value)?  toggleMaximize,TResult? Function( Request_ToggleFullscreen value)?  toggleFullscreen,TResult? Function( Request_Snap value)?  snap,TResult? Function( Request_ToggleTiling value)?  toggleTiling,TResult? Function( Request_Launch value)?  launch,TResult? Function( Request_Screenshot value)?  screenshot,TResult? Function( Request_SetWallpaper value)?  setWallpaper,TResult? Function( Request_WindowSwitcher value)?  windowSwitcher,TResult? Function( Request_Lock value)?  lock,TResult? Function( Request_DockTargets value)?  dockTargets,TResult? Function( Request_Panes value)?  panes,TResult? Function( Request_Lid value)?  lid,TResult? Function( Request_OnBattery value)?  onBattery,TResult? Function( Request_SetKeepAwake value)?  setKeepAwake,TResult? Function( Request_ReloadConfig value)?  reloadConfig,TResult? Function( Request_Quit value)?  quit,TResult? Function( Request_TestPointer value)?  testPointer,TResult? Function( Request_TestButton value)?  testButton,TResult? Function( Request_TestKey value)?  testKey,TResult? Function( Request_TestOutputSize value)?  testOutputSize,TResult? Function( Request_DaemonState value)?  daemonState,TResult? Function( Request_SetVolume value)?  setVolume,TResult? Function( Request_SetMuted value)?  setMuted,TResult? Function( Request_ChangeVolume value)?  changeVolume,TResult? Function( Request_ToggleMute value)?  toggleMute,TResult? Function( Request_ToggleMicMute value)?  toggleMicMute,TResult? Function( Request_ChangeBrightness value)?  changeBrightness,TResult? Function( Request_SetMicMuted value)?  setMicMuted,TResult? Function( Request_SetDefaultSink value)?  setDefaultSink,TResult? Function( Request_SetBrightness value)?  setBrightness,TResult? Function( Request_SetPowerProfile value)?  setPowerProfile,TResult? Function( Request_SetThermalProfile value)?  setThermalProfile,TResult? Function( Request_SetWifi value)?  setWifi,TResult? Function( Request_WifiConnect value)?  wifiConnect,TResult? Function( Request_WifiScan value)?  wifiScan,TResult? Function( Request_SetBluetooth value)?  setBluetooth,TResult? Function( Request_BluetoothConnect value)?  bluetoothConnect,TResult? Function( Request_BluetoothScan value)?  bluetoothScan,TResult? Function( Request_BluetoothPair value)?  bluetoothPair,TResult? Function( Request_BluetoothForget value)?  bluetoothForget,TResult? Function( Request_BluetoothTrust value)?  bluetoothTrust,TResult? Function( Request_BluetoothDiscoverable value)?  bluetoothDiscoverable,TResult? Function( Request_BluetoothRename value)?  bluetoothRename,TResult? Function( Request_SetDnd value)?  setDnd,TResult? Function( Request_SetFocus value)?  setFocus,TResult? Function( Request_FocusRecord value)?  focusRecord,TResult? Function( Request_FocusGate value)?  focusGate,TResult? Function( Request_FocusAnswer value)?  focusAnswer,TResult? Function( Request_FocusClearRecord value)?  focusClearRecord,TResult? Function( Request_SetDark value)?  setDark,TResult? Function( Request_PlaySound value)?  playSound,TResult? Function( Request_Media value)?  media,TResult? Function( Request_NotificationDismiss value)?  notificationDismiss,TResult? Function( Request_NotificationAction value)?  notificationAction,TResult? Function( Request_NotificationClearAll value)?  notificationClearAll,TResult? Function( Request_Power value)?  power,TResult? Function( Request_WallpaperSet value)?  wallpaperSet,TResult? Function( Request_WallpaperNext value)?  wallpaperNext,TResult? Function( Request_WallpaperPrev value)?  wallpaperPrev,TResult? Function( Request_WallpaperList value)?  wallpaperList,TResult? Function( Request_WallpaperCurrent value)?  wallpaperCurrent,TResult? Function( Request_WallpaperFavourite value)?  wallpaperFavourite,TResult? Function( Request_WallpaperPalette value)?  wallpaperPalette,TResult? Function( Request_WallpaperSearch value)?  wallpaperSearch,TResult? Function( Request_WallpaperDownload value)?  wallpaperDownload,}){
final _that = this;
switch (_that) {
case Request_CompState() when compState != null:
return compState(_that);case Request_SwitchWorkspace() when switchWorkspace != null:
return switchWorkspace(_that);case Request_CycleWorkspace() when cycleWorkspace != null:
return cycleWorkspace(_that);case Request_MoveToWorkspace() when moveToWorkspace != null:
return moveToWorkspace(_that);case Request_FocusWindow() when focusWindow != null:
return focusWindow(_that);case Request_CloseWindow() when closeWindow != null:
return closeWindow(_that);case Request_MinimizeWindow() when minimizeWindow != null:
return minimizeWindow(_that);case Request_ToggleMaximize() when toggleMaximize != null:
return toggleMaximize(_that);case Request_ToggleFullscreen() when toggleFullscreen != null:
return toggleFullscreen(_that);case Request_Snap() when snap != null:
return snap(_that);case Request_ToggleTiling() when toggleTiling != null:
return toggleTiling(_that);case Request_Launch() when launch != null:
return launch(_that);case Request_Screenshot() when screenshot != null:
return screenshot(_that);case Request_SetWallpaper() when setWallpaper != null:
return setWallpaper(_that);case Request_WindowSwitcher() when windowSwitcher != null:
return windowSwitcher(_that);case Request_Lock() when lock != null:
return lock(_that);case Request_DockTargets() when dockTargets != null:
return dockTargets(_that);case Request_Panes() when panes != null:
return panes(_that);case Request_Lid() when lid != null:
return lid(_that);case Request_OnBattery() when onBattery != null:
return onBattery(_that);case Request_SetKeepAwake() when setKeepAwake != null:
return setKeepAwake(_that);case Request_ReloadConfig() when reloadConfig != null:
return reloadConfig(_that);case Request_Quit() when quit != null:
return quit(_that);case Request_TestPointer() when testPointer != null:
return testPointer(_that);case Request_TestButton() when testButton != null:
return testButton(_that);case Request_TestKey() when testKey != null:
return testKey(_that);case Request_TestOutputSize() when testOutputSize != null:
return testOutputSize(_that);case Request_DaemonState() when daemonState != null:
return daemonState(_that);case Request_SetVolume() when setVolume != null:
return setVolume(_that);case Request_SetMuted() when setMuted != null:
return setMuted(_that);case Request_ChangeVolume() when changeVolume != null:
return changeVolume(_that);case Request_ToggleMute() when toggleMute != null:
return toggleMute(_that);case Request_ToggleMicMute() when toggleMicMute != null:
return toggleMicMute(_that);case Request_ChangeBrightness() when changeBrightness != null:
return changeBrightness(_that);case Request_SetMicMuted() when setMicMuted != null:
return setMicMuted(_that);case Request_SetDefaultSink() when setDefaultSink != null:
return setDefaultSink(_that);case Request_SetBrightness() when setBrightness != null:
return setBrightness(_that);case Request_SetPowerProfile() when setPowerProfile != null:
return setPowerProfile(_that);case Request_SetThermalProfile() when setThermalProfile != null:
return setThermalProfile(_that);case Request_SetWifi() when setWifi != null:
return setWifi(_that);case Request_WifiConnect() when wifiConnect != null:
return wifiConnect(_that);case Request_WifiScan() when wifiScan != null:
return wifiScan(_that);case Request_SetBluetooth() when setBluetooth != null:
return setBluetooth(_that);case Request_BluetoothConnect() when bluetoothConnect != null:
return bluetoothConnect(_that);case Request_BluetoothScan() when bluetoothScan != null:
return bluetoothScan(_that);case Request_BluetoothPair() when bluetoothPair != null:
return bluetoothPair(_that);case Request_BluetoothForget() when bluetoothForget != null:
return bluetoothForget(_that);case Request_BluetoothTrust() when bluetoothTrust != null:
return bluetoothTrust(_that);case Request_BluetoothDiscoverable() when bluetoothDiscoverable != null:
return bluetoothDiscoverable(_that);case Request_BluetoothRename() when bluetoothRename != null:
return bluetoothRename(_that);case Request_SetDnd() when setDnd != null:
return setDnd(_that);case Request_SetFocus() when setFocus != null:
return setFocus(_that);case Request_FocusRecord() when focusRecord != null:
return focusRecord(_that);case Request_FocusGate() when focusGate != null:
return focusGate(_that);case Request_FocusAnswer() when focusAnswer != null:
return focusAnswer(_that);case Request_FocusClearRecord() when focusClearRecord != null:
return focusClearRecord(_that);case Request_SetDark() when setDark != null:
return setDark(_that);case Request_PlaySound() when playSound != null:
return playSound(_that);case Request_Media() when media != null:
return media(_that);case Request_NotificationDismiss() when notificationDismiss != null:
return notificationDismiss(_that);case Request_NotificationAction() when notificationAction != null:
return notificationAction(_that);case Request_NotificationClearAll() when notificationClearAll != null:
return notificationClearAll(_that);case Request_Power() when power != null:
return power(_that);case Request_WallpaperSet() when wallpaperSet != null:
return wallpaperSet(_that);case Request_WallpaperNext() when wallpaperNext != null:
return wallpaperNext(_that);case Request_WallpaperPrev() when wallpaperPrev != null:
return wallpaperPrev(_that);case Request_WallpaperList() when wallpaperList != null:
return wallpaperList(_that);case Request_WallpaperCurrent() when wallpaperCurrent != null:
return wallpaperCurrent(_that);case Request_WallpaperFavourite() when wallpaperFavourite != null:
return wallpaperFavourite(_that);case Request_WallpaperPalette() when wallpaperPalette != null:
return wallpaperPalette(_that);case Request_WallpaperSearch() when wallpaperSearch != null:
return wallpaperSearch(_that);case Request_WallpaperDownload() when wallpaperDownload != null:
return wallpaperDownload(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  compState,TResult Function( int workspace)?  switchWorkspace,TResult Function( int delta)?  cycleWorkspace,TResult Function( int? window,  int workspace)?  moveToWorkspace,TResult Function( int window)?  focusWindow,TResult Function( int? window)?  closeWindow,TResult Function( int? window)?  minimizeWindow,TResult Function( int? window)?  toggleMaximize,TResult Function( int? window)?  toggleFullscreen,TResult Function( int? window,  SnapEdge edge)?  snap,TResult Function( int? workspace)?  toggleTiling,TResult Function( String command)?  launch,TResult Function( String? path,  Rect? region,  int? window)?  screenshot,TResult Function( String path)?  setWallpaper,TResult Function( bool show_)?  windowSwitcher,TResult Function()?  lock,TResult Function( List<DockTarget> targets)?  dockTargets,TResult Function( BigInt seq,  List<GlassPane> panes)?  panes,TResult Function( bool closed)?  lid,TResult Function( bool onBattery)?  onBattery,TResult Function( bool enabled)?  setKeepAwake,TResult Function()?  reloadConfig,TResult Function()?  quit,TResult Function( double x,  double y)?  testPointer,TResult Function( bool press,  bool right)?  testButton,TResult Function( int code)?  testKey,TResult Function( int width,  int height)?  testOutputSize,TResult Function()?  daemonState,TResult Function( int percent)?  setVolume,TResult Function( bool muted)?  setMuted,TResult Function( int delta)?  changeVolume,TResult Function()?  toggleMute,TResult Function()?  toggleMicMute,TResult Function( int delta)?  changeBrightness,TResult Function( bool muted)?  setMicMuted,TResult Function( String name)?  setDefaultSink,TResult Function( int percent)?  setBrightness,TResult Function( String profile)?  setPowerProfile,TResult Function( String profile)?  setThermalProfile,TResult Function( bool enabled)?  setWifi,TResult Function( String ssid,  String? password)?  wifiConnect,TResult Function()?  wifiScan,TResult Function( bool enabled)?  setBluetooth,TResult Function( String address,  bool connect)?  bluetoothConnect,TResult Function( bool enabled)?  bluetoothScan,TResult Function( String address)?  bluetoothPair,TResult Function( String address)?  bluetoothForget,TResult Function( String address,  bool trusted)?  bluetoothTrust,TResult Function( bool enabled)?  bluetoothDiscoverable,TResult Function( String alias)?  bluetoothRename,TResult Function( bool enabled)?  setDnd,TResult Function( bool enabled,  String profile,  int? minutes,  PlatformInt64? untilMs)?  setFocus,TResult Function()?  focusRecord,TResult Function( List<String> apps)?  focusGate,TResult Function( int window,  bool? open)?  focusAnswer,TResult Function()?  focusClearRecord,TResult Function( bool enabled)?  setDark,TResult Function( String id,  bool preview)?  playSound,TResult Function( MediaAction action)?  media,TResult Function( int id)?  notificationDismiss,TResult Function( int id,  String action)?  notificationAction,TResult Function()?  notificationClearAll,TResult Function( PowerAction action)?  power,TResult Function( String target)?  wallpaperSet,TResult Function()?  wallpaperNext,TResult Function()?  wallpaperPrev,TResult Function( String? folder)?  wallpaperList,TResult Function()?  wallpaperCurrent,TResult Function( String path,  bool favourite)?  wallpaperFavourite,TResult Function( String path)?  wallpaperPalette,TResult Function( String source,  String query,  bool anime,  int page)?  wallpaperSearch,TResult Function( OnlineItem item)?  wallpaperDownload,required TResult orElse(),}) {final _that = this;
switch (_that) {
case Request_CompState() when compState != null:
return compState();case Request_SwitchWorkspace() when switchWorkspace != null:
return switchWorkspace(_that.workspace);case Request_CycleWorkspace() when cycleWorkspace != null:
return cycleWorkspace(_that.delta);case Request_MoveToWorkspace() when moveToWorkspace != null:
return moveToWorkspace(_that.window,_that.workspace);case Request_FocusWindow() when focusWindow != null:
return focusWindow(_that.window);case Request_CloseWindow() when closeWindow != null:
return closeWindow(_that.window);case Request_MinimizeWindow() when minimizeWindow != null:
return minimizeWindow(_that.window);case Request_ToggleMaximize() when toggleMaximize != null:
return toggleMaximize(_that.window);case Request_ToggleFullscreen() when toggleFullscreen != null:
return toggleFullscreen(_that.window);case Request_Snap() when snap != null:
return snap(_that.window,_that.edge);case Request_ToggleTiling() when toggleTiling != null:
return toggleTiling(_that.workspace);case Request_Launch() when launch != null:
return launch(_that.command);case Request_Screenshot() when screenshot != null:
return screenshot(_that.path,_that.region,_that.window);case Request_SetWallpaper() when setWallpaper != null:
return setWallpaper(_that.path);case Request_WindowSwitcher() when windowSwitcher != null:
return windowSwitcher(_that.show_);case Request_Lock() when lock != null:
return lock();case Request_DockTargets() when dockTargets != null:
return dockTargets(_that.targets);case Request_Panes() when panes != null:
return panes(_that.seq,_that.panes);case Request_Lid() when lid != null:
return lid(_that.closed);case Request_OnBattery() when onBattery != null:
return onBattery(_that.onBattery);case Request_SetKeepAwake() when setKeepAwake != null:
return setKeepAwake(_that.enabled);case Request_ReloadConfig() when reloadConfig != null:
return reloadConfig();case Request_Quit() when quit != null:
return quit();case Request_TestPointer() when testPointer != null:
return testPointer(_that.x,_that.y);case Request_TestButton() when testButton != null:
return testButton(_that.press,_that.right);case Request_TestKey() when testKey != null:
return testKey(_that.code);case Request_TestOutputSize() when testOutputSize != null:
return testOutputSize(_that.width,_that.height);case Request_DaemonState() when daemonState != null:
return daemonState();case Request_SetVolume() when setVolume != null:
return setVolume(_that.percent);case Request_SetMuted() when setMuted != null:
return setMuted(_that.muted);case Request_ChangeVolume() when changeVolume != null:
return changeVolume(_that.delta);case Request_ToggleMute() when toggleMute != null:
return toggleMute();case Request_ToggleMicMute() when toggleMicMute != null:
return toggleMicMute();case Request_ChangeBrightness() when changeBrightness != null:
return changeBrightness(_that.delta);case Request_SetMicMuted() when setMicMuted != null:
return setMicMuted(_that.muted);case Request_SetDefaultSink() when setDefaultSink != null:
return setDefaultSink(_that.name);case Request_SetBrightness() when setBrightness != null:
return setBrightness(_that.percent);case Request_SetPowerProfile() when setPowerProfile != null:
return setPowerProfile(_that.profile);case Request_SetThermalProfile() when setThermalProfile != null:
return setThermalProfile(_that.profile);case Request_SetWifi() when setWifi != null:
return setWifi(_that.enabled);case Request_WifiConnect() when wifiConnect != null:
return wifiConnect(_that.ssid,_that.password);case Request_WifiScan() when wifiScan != null:
return wifiScan();case Request_SetBluetooth() when setBluetooth != null:
return setBluetooth(_that.enabled);case Request_BluetoothConnect() when bluetoothConnect != null:
return bluetoothConnect(_that.address,_that.connect);case Request_BluetoothScan() when bluetoothScan != null:
return bluetoothScan(_that.enabled);case Request_BluetoothPair() when bluetoothPair != null:
return bluetoothPair(_that.address);case Request_BluetoothForget() when bluetoothForget != null:
return bluetoothForget(_that.address);case Request_BluetoothTrust() when bluetoothTrust != null:
return bluetoothTrust(_that.address,_that.trusted);case Request_BluetoothDiscoverable() when bluetoothDiscoverable != null:
return bluetoothDiscoverable(_that.enabled);case Request_BluetoothRename() when bluetoothRename != null:
return bluetoothRename(_that.alias);case Request_SetDnd() when setDnd != null:
return setDnd(_that.enabled);case Request_SetFocus() when setFocus != null:
return setFocus(_that.enabled,_that.profile,_that.minutes,_that.untilMs);case Request_FocusRecord() when focusRecord != null:
return focusRecord();case Request_FocusGate() when focusGate != null:
return focusGate(_that.apps);case Request_FocusAnswer() when focusAnswer != null:
return focusAnswer(_that.window,_that.open);case Request_FocusClearRecord() when focusClearRecord != null:
return focusClearRecord();case Request_SetDark() when setDark != null:
return setDark(_that.enabled);case Request_PlaySound() when playSound != null:
return playSound(_that.id,_that.preview);case Request_Media() when media != null:
return media(_that.action);case Request_NotificationDismiss() when notificationDismiss != null:
return notificationDismiss(_that.id);case Request_NotificationAction() when notificationAction != null:
return notificationAction(_that.id,_that.action);case Request_NotificationClearAll() when notificationClearAll != null:
return notificationClearAll();case Request_Power() when power != null:
return power(_that.action);case Request_WallpaperSet() when wallpaperSet != null:
return wallpaperSet(_that.target);case Request_WallpaperNext() when wallpaperNext != null:
return wallpaperNext();case Request_WallpaperPrev() when wallpaperPrev != null:
return wallpaperPrev();case Request_WallpaperList() when wallpaperList != null:
return wallpaperList(_that.folder);case Request_WallpaperCurrent() when wallpaperCurrent != null:
return wallpaperCurrent();case Request_WallpaperFavourite() when wallpaperFavourite != null:
return wallpaperFavourite(_that.path,_that.favourite);case Request_WallpaperPalette() when wallpaperPalette != null:
return wallpaperPalette(_that.path);case Request_WallpaperSearch() when wallpaperSearch != null:
return wallpaperSearch(_that.source,_that.query,_that.anime,_that.page);case Request_WallpaperDownload() when wallpaperDownload != null:
return wallpaperDownload(_that.item);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  compState,required TResult Function( int workspace)  switchWorkspace,required TResult Function( int delta)  cycleWorkspace,required TResult Function( int? window,  int workspace)  moveToWorkspace,required TResult Function( int window)  focusWindow,required TResult Function( int? window)  closeWindow,required TResult Function( int? window)  minimizeWindow,required TResult Function( int? window)  toggleMaximize,required TResult Function( int? window)  toggleFullscreen,required TResult Function( int? window,  SnapEdge edge)  snap,required TResult Function( int? workspace)  toggleTiling,required TResult Function( String command)  launch,required TResult Function( String? path,  Rect? region,  int? window)  screenshot,required TResult Function( String path)  setWallpaper,required TResult Function( bool show_)  windowSwitcher,required TResult Function()  lock,required TResult Function( List<DockTarget> targets)  dockTargets,required TResult Function( BigInt seq,  List<GlassPane> panes)  panes,required TResult Function( bool closed)  lid,required TResult Function( bool onBattery)  onBattery,required TResult Function( bool enabled)  setKeepAwake,required TResult Function()  reloadConfig,required TResult Function()  quit,required TResult Function( double x,  double y)  testPointer,required TResult Function( bool press,  bool right)  testButton,required TResult Function( int code)  testKey,required TResult Function( int width,  int height)  testOutputSize,required TResult Function()  daemonState,required TResult Function( int percent)  setVolume,required TResult Function( bool muted)  setMuted,required TResult Function( int delta)  changeVolume,required TResult Function()  toggleMute,required TResult Function()  toggleMicMute,required TResult Function( int delta)  changeBrightness,required TResult Function( bool muted)  setMicMuted,required TResult Function( String name)  setDefaultSink,required TResult Function( int percent)  setBrightness,required TResult Function( String profile)  setPowerProfile,required TResult Function( String profile)  setThermalProfile,required TResult Function( bool enabled)  setWifi,required TResult Function( String ssid,  String? password)  wifiConnect,required TResult Function()  wifiScan,required TResult Function( bool enabled)  setBluetooth,required TResult Function( String address,  bool connect)  bluetoothConnect,required TResult Function( bool enabled)  bluetoothScan,required TResult Function( String address)  bluetoothPair,required TResult Function( String address)  bluetoothForget,required TResult Function( String address,  bool trusted)  bluetoothTrust,required TResult Function( bool enabled)  bluetoothDiscoverable,required TResult Function( String alias)  bluetoothRename,required TResult Function( bool enabled)  setDnd,required TResult Function( bool enabled,  String profile,  int? minutes,  PlatformInt64? untilMs)  setFocus,required TResult Function()  focusRecord,required TResult Function( List<String> apps)  focusGate,required TResult Function( int window,  bool? open)  focusAnswer,required TResult Function()  focusClearRecord,required TResult Function( bool enabled)  setDark,required TResult Function( String id,  bool preview)  playSound,required TResult Function( MediaAction action)  media,required TResult Function( int id)  notificationDismiss,required TResult Function( int id,  String action)  notificationAction,required TResult Function()  notificationClearAll,required TResult Function( PowerAction action)  power,required TResult Function( String target)  wallpaperSet,required TResult Function()  wallpaperNext,required TResult Function()  wallpaperPrev,required TResult Function( String? folder)  wallpaperList,required TResult Function()  wallpaperCurrent,required TResult Function( String path,  bool favourite)  wallpaperFavourite,required TResult Function( String path)  wallpaperPalette,required TResult Function( String source,  String query,  bool anime,  int page)  wallpaperSearch,required TResult Function( OnlineItem item)  wallpaperDownload,}) {final _that = this;
switch (_that) {
case Request_CompState():
return compState();case Request_SwitchWorkspace():
return switchWorkspace(_that.workspace);case Request_CycleWorkspace():
return cycleWorkspace(_that.delta);case Request_MoveToWorkspace():
return moveToWorkspace(_that.window,_that.workspace);case Request_FocusWindow():
return focusWindow(_that.window);case Request_CloseWindow():
return closeWindow(_that.window);case Request_MinimizeWindow():
return minimizeWindow(_that.window);case Request_ToggleMaximize():
return toggleMaximize(_that.window);case Request_ToggleFullscreen():
return toggleFullscreen(_that.window);case Request_Snap():
return snap(_that.window,_that.edge);case Request_ToggleTiling():
return toggleTiling(_that.workspace);case Request_Launch():
return launch(_that.command);case Request_Screenshot():
return screenshot(_that.path,_that.region,_that.window);case Request_SetWallpaper():
return setWallpaper(_that.path);case Request_WindowSwitcher():
return windowSwitcher(_that.show_);case Request_Lock():
return lock();case Request_DockTargets():
return dockTargets(_that.targets);case Request_Panes():
return panes(_that.seq,_that.panes);case Request_Lid():
return lid(_that.closed);case Request_OnBattery():
return onBattery(_that.onBattery);case Request_SetKeepAwake():
return setKeepAwake(_that.enabled);case Request_ReloadConfig():
return reloadConfig();case Request_Quit():
return quit();case Request_TestPointer():
return testPointer(_that.x,_that.y);case Request_TestButton():
return testButton(_that.press,_that.right);case Request_TestKey():
return testKey(_that.code);case Request_TestOutputSize():
return testOutputSize(_that.width,_that.height);case Request_DaemonState():
return daemonState();case Request_SetVolume():
return setVolume(_that.percent);case Request_SetMuted():
return setMuted(_that.muted);case Request_ChangeVolume():
return changeVolume(_that.delta);case Request_ToggleMute():
return toggleMute();case Request_ToggleMicMute():
return toggleMicMute();case Request_ChangeBrightness():
return changeBrightness(_that.delta);case Request_SetMicMuted():
return setMicMuted(_that.muted);case Request_SetDefaultSink():
return setDefaultSink(_that.name);case Request_SetBrightness():
return setBrightness(_that.percent);case Request_SetPowerProfile():
return setPowerProfile(_that.profile);case Request_SetThermalProfile():
return setThermalProfile(_that.profile);case Request_SetWifi():
return setWifi(_that.enabled);case Request_WifiConnect():
return wifiConnect(_that.ssid,_that.password);case Request_WifiScan():
return wifiScan();case Request_SetBluetooth():
return setBluetooth(_that.enabled);case Request_BluetoothConnect():
return bluetoothConnect(_that.address,_that.connect);case Request_BluetoothScan():
return bluetoothScan(_that.enabled);case Request_BluetoothPair():
return bluetoothPair(_that.address);case Request_BluetoothForget():
return bluetoothForget(_that.address);case Request_BluetoothTrust():
return bluetoothTrust(_that.address,_that.trusted);case Request_BluetoothDiscoverable():
return bluetoothDiscoverable(_that.enabled);case Request_BluetoothRename():
return bluetoothRename(_that.alias);case Request_SetDnd():
return setDnd(_that.enabled);case Request_SetFocus():
return setFocus(_that.enabled,_that.profile,_that.minutes,_that.untilMs);case Request_FocusRecord():
return focusRecord();case Request_FocusGate():
return focusGate(_that.apps);case Request_FocusAnswer():
return focusAnswer(_that.window,_that.open);case Request_FocusClearRecord():
return focusClearRecord();case Request_SetDark():
return setDark(_that.enabled);case Request_PlaySound():
return playSound(_that.id,_that.preview);case Request_Media():
return media(_that.action);case Request_NotificationDismiss():
return notificationDismiss(_that.id);case Request_NotificationAction():
return notificationAction(_that.id,_that.action);case Request_NotificationClearAll():
return notificationClearAll();case Request_Power():
return power(_that.action);case Request_WallpaperSet():
return wallpaperSet(_that.target);case Request_WallpaperNext():
return wallpaperNext();case Request_WallpaperPrev():
return wallpaperPrev();case Request_WallpaperList():
return wallpaperList(_that.folder);case Request_WallpaperCurrent():
return wallpaperCurrent();case Request_WallpaperFavourite():
return wallpaperFavourite(_that.path,_that.favourite);case Request_WallpaperPalette():
return wallpaperPalette(_that.path);case Request_WallpaperSearch():
return wallpaperSearch(_that.source,_that.query,_that.anime,_that.page);case Request_WallpaperDownload():
return wallpaperDownload(_that.item);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  compState,TResult? Function( int workspace)?  switchWorkspace,TResult? Function( int delta)?  cycleWorkspace,TResult? Function( int? window,  int workspace)?  moveToWorkspace,TResult? Function( int window)?  focusWindow,TResult? Function( int? window)?  closeWindow,TResult? Function( int? window)?  minimizeWindow,TResult? Function( int? window)?  toggleMaximize,TResult? Function( int? window)?  toggleFullscreen,TResult? Function( int? window,  SnapEdge edge)?  snap,TResult? Function( int? workspace)?  toggleTiling,TResult? Function( String command)?  launch,TResult? Function( String? path,  Rect? region,  int? window)?  screenshot,TResult? Function( String path)?  setWallpaper,TResult? Function( bool show_)?  windowSwitcher,TResult? Function()?  lock,TResult? Function( List<DockTarget> targets)?  dockTargets,TResult? Function( BigInt seq,  List<GlassPane> panes)?  panes,TResult? Function( bool closed)?  lid,TResult? Function( bool onBattery)?  onBattery,TResult? Function( bool enabled)?  setKeepAwake,TResult? Function()?  reloadConfig,TResult? Function()?  quit,TResult? Function( double x,  double y)?  testPointer,TResult? Function( bool press,  bool right)?  testButton,TResult? Function( int code)?  testKey,TResult? Function( int width,  int height)?  testOutputSize,TResult? Function()?  daemonState,TResult? Function( int percent)?  setVolume,TResult? Function( bool muted)?  setMuted,TResult? Function( int delta)?  changeVolume,TResult? Function()?  toggleMute,TResult? Function()?  toggleMicMute,TResult? Function( int delta)?  changeBrightness,TResult? Function( bool muted)?  setMicMuted,TResult? Function( String name)?  setDefaultSink,TResult? Function( int percent)?  setBrightness,TResult? Function( String profile)?  setPowerProfile,TResult? Function( String profile)?  setThermalProfile,TResult? Function( bool enabled)?  setWifi,TResult? Function( String ssid,  String? password)?  wifiConnect,TResult? Function()?  wifiScan,TResult? Function( bool enabled)?  setBluetooth,TResult? Function( String address,  bool connect)?  bluetoothConnect,TResult? Function( bool enabled)?  bluetoothScan,TResult? Function( String address)?  bluetoothPair,TResult? Function( String address)?  bluetoothForget,TResult? Function( String address,  bool trusted)?  bluetoothTrust,TResult? Function( bool enabled)?  bluetoothDiscoverable,TResult? Function( String alias)?  bluetoothRename,TResult? Function( bool enabled)?  setDnd,TResult? Function( bool enabled,  String profile,  int? minutes,  PlatformInt64? untilMs)?  setFocus,TResult? Function()?  focusRecord,TResult? Function( List<String> apps)?  focusGate,TResult? Function( int window,  bool? open)?  focusAnswer,TResult? Function()?  focusClearRecord,TResult? Function( bool enabled)?  setDark,TResult? Function( String id,  bool preview)?  playSound,TResult? Function( MediaAction action)?  media,TResult? Function( int id)?  notificationDismiss,TResult? Function( int id,  String action)?  notificationAction,TResult? Function()?  notificationClearAll,TResult? Function( PowerAction action)?  power,TResult? Function( String target)?  wallpaperSet,TResult? Function()?  wallpaperNext,TResult? Function()?  wallpaperPrev,TResult? Function( String? folder)?  wallpaperList,TResult? Function()?  wallpaperCurrent,TResult? Function( String path,  bool favourite)?  wallpaperFavourite,TResult? Function( String path)?  wallpaperPalette,TResult? Function( String source,  String query,  bool anime,  int page)?  wallpaperSearch,TResult? Function( OnlineItem item)?  wallpaperDownload,}) {final _that = this;
switch (_that) {
case Request_CompState() when compState != null:
return compState();case Request_SwitchWorkspace() when switchWorkspace != null:
return switchWorkspace(_that.workspace);case Request_CycleWorkspace() when cycleWorkspace != null:
return cycleWorkspace(_that.delta);case Request_MoveToWorkspace() when moveToWorkspace != null:
return moveToWorkspace(_that.window,_that.workspace);case Request_FocusWindow() when focusWindow != null:
return focusWindow(_that.window);case Request_CloseWindow() when closeWindow != null:
return closeWindow(_that.window);case Request_MinimizeWindow() when minimizeWindow != null:
return minimizeWindow(_that.window);case Request_ToggleMaximize() when toggleMaximize != null:
return toggleMaximize(_that.window);case Request_ToggleFullscreen() when toggleFullscreen != null:
return toggleFullscreen(_that.window);case Request_Snap() when snap != null:
return snap(_that.window,_that.edge);case Request_ToggleTiling() when toggleTiling != null:
return toggleTiling(_that.workspace);case Request_Launch() when launch != null:
return launch(_that.command);case Request_Screenshot() when screenshot != null:
return screenshot(_that.path,_that.region,_that.window);case Request_SetWallpaper() when setWallpaper != null:
return setWallpaper(_that.path);case Request_WindowSwitcher() when windowSwitcher != null:
return windowSwitcher(_that.show_);case Request_Lock() when lock != null:
return lock();case Request_DockTargets() when dockTargets != null:
return dockTargets(_that.targets);case Request_Panes() when panes != null:
return panes(_that.seq,_that.panes);case Request_Lid() when lid != null:
return lid(_that.closed);case Request_OnBattery() when onBattery != null:
return onBattery(_that.onBattery);case Request_SetKeepAwake() when setKeepAwake != null:
return setKeepAwake(_that.enabled);case Request_ReloadConfig() when reloadConfig != null:
return reloadConfig();case Request_Quit() when quit != null:
return quit();case Request_TestPointer() when testPointer != null:
return testPointer(_that.x,_that.y);case Request_TestButton() when testButton != null:
return testButton(_that.press,_that.right);case Request_TestKey() when testKey != null:
return testKey(_that.code);case Request_TestOutputSize() when testOutputSize != null:
return testOutputSize(_that.width,_that.height);case Request_DaemonState() when daemonState != null:
return daemonState();case Request_SetVolume() when setVolume != null:
return setVolume(_that.percent);case Request_SetMuted() when setMuted != null:
return setMuted(_that.muted);case Request_ChangeVolume() when changeVolume != null:
return changeVolume(_that.delta);case Request_ToggleMute() when toggleMute != null:
return toggleMute();case Request_ToggleMicMute() when toggleMicMute != null:
return toggleMicMute();case Request_ChangeBrightness() when changeBrightness != null:
return changeBrightness(_that.delta);case Request_SetMicMuted() when setMicMuted != null:
return setMicMuted(_that.muted);case Request_SetDefaultSink() when setDefaultSink != null:
return setDefaultSink(_that.name);case Request_SetBrightness() when setBrightness != null:
return setBrightness(_that.percent);case Request_SetPowerProfile() when setPowerProfile != null:
return setPowerProfile(_that.profile);case Request_SetThermalProfile() when setThermalProfile != null:
return setThermalProfile(_that.profile);case Request_SetWifi() when setWifi != null:
return setWifi(_that.enabled);case Request_WifiConnect() when wifiConnect != null:
return wifiConnect(_that.ssid,_that.password);case Request_WifiScan() when wifiScan != null:
return wifiScan();case Request_SetBluetooth() when setBluetooth != null:
return setBluetooth(_that.enabled);case Request_BluetoothConnect() when bluetoothConnect != null:
return bluetoothConnect(_that.address,_that.connect);case Request_BluetoothScan() when bluetoothScan != null:
return bluetoothScan(_that.enabled);case Request_BluetoothPair() when bluetoothPair != null:
return bluetoothPair(_that.address);case Request_BluetoothForget() when bluetoothForget != null:
return bluetoothForget(_that.address);case Request_BluetoothTrust() when bluetoothTrust != null:
return bluetoothTrust(_that.address,_that.trusted);case Request_BluetoothDiscoverable() when bluetoothDiscoverable != null:
return bluetoothDiscoverable(_that.enabled);case Request_BluetoothRename() when bluetoothRename != null:
return bluetoothRename(_that.alias);case Request_SetDnd() when setDnd != null:
return setDnd(_that.enabled);case Request_SetFocus() when setFocus != null:
return setFocus(_that.enabled,_that.profile,_that.minutes,_that.untilMs);case Request_FocusRecord() when focusRecord != null:
return focusRecord();case Request_FocusGate() when focusGate != null:
return focusGate(_that.apps);case Request_FocusAnswer() when focusAnswer != null:
return focusAnswer(_that.window,_that.open);case Request_FocusClearRecord() when focusClearRecord != null:
return focusClearRecord();case Request_SetDark() when setDark != null:
return setDark(_that.enabled);case Request_PlaySound() when playSound != null:
return playSound(_that.id,_that.preview);case Request_Media() when media != null:
return media(_that.action);case Request_NotificationDismiss() when notificationDismiss != null:
return notificationDismiss(_that.id);case Request_NotificationAction() when notificationAction != null:
return notificationAction(_that.id,_that.action);case Request_NotificationClearAll() when notificationClearAll != null:
return notificationClearAll();case Request_Power() when power != null:
return power(_that.action);case Request_WallpaperSet() when wallpaperSet != null:
return wallpaperSet(_that.target);case Request_WallpaperNext() when wallpaperNext != null:
return wallpaperNext();case Request_WallpaperPrev() when wallpaperPrev != null:
return wallpaperPrev();case Request_WallpaperList() when wallpaperList != null:
return wallpaperList(_that.folder);case Request_WallpaperCurrent() when wallpaperCurrent != null:
return wallpaperCurrent();case Request_WallpaperFavourite() when wallpaperFavourite != null:
return wallpaperFavourite(_that.path,_that.favourite);case Request_WallpaperPalette() when wallpaperPalette != null:
return wallpaperPalette(_that.path);case Request_WallpaperSearch() when wallpaperSearch != null:
return wallpaperSearch(_that.source,_that.query,_that.anime,_that.page);case Request_WallpaperDownload() when wallpaperDownload != null:
return wallpaperDownload(_that.item);case _:
  return null;

}
}

}

/// @nodoc


class Request_CompState extends Request {
  const Request_CompState(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_CompState);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.compState()';
}


}




/// @nodoc


class Request_SwitchWorkspace extends Request {
  const Request_SwitchWorkspace({required this.workspace}): super._();
  

 final  int workspace;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SwitchWorkspaceCopyWith<Request_SwitchWorkspace> get copyWith => _$Request_SwitchWorkspaceCopyWithImpl<Request_SwitchWorkspace>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SwitchWorkspace&&(identical(other.workspace, workspace) || other.workspace == workspace));
}


@override
int get hashCode => Object.hash(runtimeType,workspace);

@override
String toString() {
  return 'Request.switchWorkspace(workspace: $workspace)';
}


}

/// @nodoc
abstract mixin class $Request_SwitchWorkspaceCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SwitchWorkspaceCopyWith(Request_SwitchWorkspace value, $Res Function(Request_SwitchWorkspace) _then) = _$Request_SwitchWorkspaceCopyWithImpl;
@useResult
$Res call({
 int workspace
});




}
/// @nodoc
class _$Request_SwitchWorkspaceCopyWithImpl<$Res>
    implements $Request_SwitchWorkspaceCopyWith<$Res> {
  _$Request_SwitchWorkspaceCopyWithImpl(this._self, this._then);

  final Request_SwitchWorkspace _self;
  final $Res Function(Request_SwitchWorkspace) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? workspace = null,}) {
  return _then(Request_SwitchWorkspace(
workspace: null == workspace ? _self.workspace : workspace // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_CycleWorkspace extends Request {
  const Request_CycleWorkspace({required this.delta}): super._();
  

 final  int delta;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_CycleWorkspaceCopyWith<Request_CycleWorkspace> get copyWith => _$Request_CycleWorkspaceCopyWithImpl<Request_CycleWorkspace>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_CycleWorkspace&&(identical(other.delta, delta) || other.delta == delta));
}


@override
int get hashCode => Object.hash(runtimeType,delta);

@override
String toString() {
  return 'Request.cycleWorkspace(delta: $delta)';
}


}

/// @nodoc
abstract mixin class $Request_CycleWorkspaceCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_CycleWorkspaceCopyWith(Request_CycleWorkspace value, $Res Function(Request_CycleWorkspace) _then) = _$Request_CycleWorkspaceCopyWithImpl;
@useResult
$Res call({
 int delta
});




}
/// @nodoc
class _$Request_CycleWorkspaceCopyWithImpl<$Res>
    implements $Request_CycleWorkspaceCopyWith<$Res> {
  _$Request_CycleWorkspaceCopyWithImpl(this._self, this._then);

  final Request_CycleWorkspace _self;
  final $Res Function(Request_CycleWorkspace) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? delta = null,}) {
  return _then(Request_CycleWorkspace(
delta: null == delta ? _self.delta : delta // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_MoveToWorkspace extends Request {
  const Request_MoveToWorkspace({this.window, required this.workspace}): super._();
  

 final  int? window;
 final  int workspace;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_MoveToWorkspaceCopyWith<Request_MoveToWorkspace> get copyWith => _$Request_MoveToWorkspaceCopyWithImpl<Request_MoveToWorkspace>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_MoveToWorkspace&&(identical(other.window, window) || other.window == window)&&(identical(other.workspace, workspace) || other.workspace == workspace));
}


@override
int get hashCode => Object.hash(runtimeType,window,workspace);

@override
String toString() {
  return 'Request.moveToWorkspace(window: $window, workspace: $workspace)';
}


}

/// @nodoc
abstract mixin class $Request_MoveToWorkspaceCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_MoveToWorkspaceCopyWith(Request_MoveToWorkspace value, $Res Function(Request_MoveToWorkspace) _then) = _$Request_MoveToWorkspaceCopyWithImpl;
@useResult
$Res call({
 int? window, int workspace
});




}
/// @nodoc
class _$Request_MoveToWorkspaceCopyWithImpl<$Res>
    implements $Request_MoveToWorkspaceCopyWith<$Res> {
  _$Request_MoveToWorkspaceCopyWithImpl(this._self, this._then);

  final Request_MoveToWorkspace _self;
  final $Res Function(Request_MoveToWorkspace) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = freezed,Object? workspace = null,}) {
  return _then(Request_MoveToWorkspace(
window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,workspace: null == workspace ? _self.workspace : workspace // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_FocusWindow extends Request {
  const Request_FocusWindow({required this.window}): super._();
  

 final  int window;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_FocusWindowCopyWith<Request_FocusWindow> get copyWith => _$Request_FocusWindowCopyWithImpl<Request_FocusWindow>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_FocusWindow&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,window);

@override
String toString() {
  return 'Request.focusWindow(window: $window)';
}


}

/// @nodoc
abstract mixin class $Request_FocusWindowCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_FocusWindowCopyWith(Request_FocusWindow value, $Res Function(Request_FocusWindow) _then) = _$Request_FocusWindowCopyWithImpl;
@useResult
$Res call({
 int window
});




}
/// @nodoc
class _$Request_FocusWindowCopyWithImpl<$Res>
    implements $Request_FocusWindowCopyWith<$Res> {
  _$Request_FocusWindowCopyWithImpl(this._self, this._then);

  final Request_FocusWindow _self;
  final $Res Function(Request_FocusWindow) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = null,}) {
  return _then(Request_FocusWindow(
window: null == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_CloseWindow extends Request {
  const Request_CloseWindow({this.window}): super._();
  

 final  int? window;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_CloseWindowCopyWith<Request_CloseWindow> get copyWith => _$Request_CloseWindowCopyWithImpl<Request_CloseWindow>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_CloseWindow&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,window);

@override
String toString() {
  return 'Request.closeWindow(window: $window)';
}


}

/// @nodoc
abstract mixin class $Request_CloseWindowCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_CloseWindowCopyWith(Request_CloseWindow value, $Res Function(Request_CloseWindow) _then) = _$Request_CloseWindowCopyWithImpl;
@useResult
$Res call({
 int? window
});




}
/// @nodoc
class _$Request_CloseWindowCopyWithImpl<$Res>
    implements $Request_CloseWindowCopyWith<$Res> {
  _$Request_CloseWindowCopyWithImpl(this._self, this._then);

  final Request_CloseWindow _self;
  final $Res Function(Request_CloseWindow) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = freezed,}) {
  return _then(Request_CloseWindow(
window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class Request_MinimizeWindow extends Request {
  const Request_MinimizeWindow({this.window}): super._();
  

 final  int? window;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_MinimizeWindowCopyWith<Request_MinimizeWindow> get copyWith => _$Request_MinimizeWindowCopyWithImpl<Request_MinimizeWindow>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_MinimizeWindow&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,window);

@override
String toString() {
  return 'Request.minimizeWindow(window: $window)';
}


}

/// @nodoc
abstract mixin class $Request_MinimizeWindowCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_MinimizeWindowCopyWith(Request_MinimizeWindow value, $Res Function(Request_MinimizeWindow) _then) = _$Request_MinimizeWindowCopyWithImpl;
@useResult
$Res call({
 int? window
});




}
/// @nodoc
class _$Request_MinimizeWindowCopyWithImpl<$Res>
    implements $Request_MinimizeWindowCopyWith<$Res> {
  _$Request_MinimizeWindowCopyWithImpl(this._self, this._then);

  final Request_MinimizeWindow _self;
  final $Res Function(Request_MinimizeWindow) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = freezed,}) {
  return _then(Request_MinimizeWindow(
window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class Request_ToggleMaximize extends Request {
  const Request_ToggleMaximize({this.window}): super._();
  

 final  int? window;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_ToggleMaximizeCopyWith<Request_ToggleMaximize> get copyWith => _$Request_ToggleMaximizeCopyWithImpl<Request_ToggleMaximize>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ToggleMaximize&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,window);

@override
String toString() {
  return 'Request.toggleMaximize(window: $window)';
}


}

/// @nodoc
abstract mixin class $Request_ToggleMaximizeCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_ToggleMaximizeCopyWith(Request_ToggleMaximize value, $Res Function(Request_ToggleMaximize) _then) = _$Request_ToggleMaximizeCopyWithImpl;
@useResult
$Res call({
 int? window
});




}
/// @nodoc
class _$Request_ToggleMaximizeCopyWithImpl<$Res>
    implements $Request_ToggleMaximizeCopyWith<$Res> {
  _$Request_ToggleMaximizeCopyWithImpl(this._self, this._then);

  final Request_ToggleMaximize _self;
  final $Res Function(Request_ToggleMaximize) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = freezed,}) {
  return _then(Request_ToggleMaximize(
window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class Request_ToggleFullscreen extends Request {
  const Request_ToggleFullscreen({this.window}): super._();
  

 final  int? window;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_ToggleFullscreenCopyWith<Request_ToggleFullscreen> get copyWith => _$Request_ToggleFullscreenCopyWithImpl<Request_ToggleFullscreen>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ToggleFullscreen&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,window);

@override
String toString() {
  return 'Request.toggleFullscreen(window: $window)';
}


}

/// @nodoc
abstract mixin class $Request_ToggleFullscreenCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_ToggleFullscreenCopyWith(Request_ToggleFullscreen value, $Res Function(Request_ToggleFullscreen) _then) = _$Request_ToggleFullscreenCopyWithImpl;
@useResult
$Res call({
 int? window
});




}
/// @nodoc
class _$Request_ToggleFullscreenCopyWithImpl<$Res>
    implements $Request_ToggleFullscreenCopyWith<$Res> {
  _$Request_ToggleFullscreenCopyWithImpl(this._self, this._then);

  final Request_ToggleFullscreen _self;
  final $Res Function(Request_ToggleFullscreen) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = freezed,}) {
  return _then(Request_ToggleFullscreen(
window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class Request_Snap extends Request {
  const Request_Snap({this.window, required this.edge}): super._();
  

 final  int? window;
 final  SnapEdge edge;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SnapCopyWith<Request_Snap> get copyWith => _$Request_SnapCopyWithImpl<Request_Snap>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Snap&&(identical(other.window, window) || other.window == window)&&(identical(other.edge, edge) || other.edge == edge));
}


@override
int get hashCode => Object.hash(runtimeType,window,edge);

@override
String toString() {
  return 'Request.snap(window: $window, edge: $edge)';
}


}

/// @nodoc
abstract mixin class $Request_SnapCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SnapCopyWith(Request_Snap value, $Res Function(Request_Snap) _then) = _$Request_SnapCopyWithImpl;
@useResult
$Res call({
 int? window, SnapEdge edge
});




}
/// @nodoc
class _$Request_SnapCopyWithImpl<$Res>
    implements $Request_SnapCopyWith<$Res> {
  _$Request_SnapCopyWithImpl(this._self, this._then);

  final Request_Snap _self;
  final $Res Function(Request_Snap) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = freezed,Object? edge = null,}) {
  return _then(Request_Snap(
window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,edge: null == edge ? _self.edge : edge // ignore: cast_nullable_to_non_nullable
as SnapEdge,
  ));
}


}

/// @nodoc


class Request_ToggleTiling extends Request {
  const Request_ToggleTiling({this.workspace}): super._();
  

 final  int? workspace;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_ToggleTilingCopyWith<Request_ToggleTiling> get copyWith => _$Request_ToggleTilingCopyWithImpl<Request_ToggleTiling>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ToggleTiling&&(identical(other.workspace, workspace) || other.workspace == workspace));
}


@override
int get hashCode => Object.hash(runtimeType,workspace);

@override
String toString() {
  return 'Request.toggleTiling(workspace: $workspace)';
}


}

/// @nodoc
abstract mixin class $Request_ToggleTilingCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_ToggleTilingCopyWith(Request_ToggleTiling value, $Res Function(Request_ToggleTiling) _then) = _$Request_ToggleTilingCopyWithImpl;
@useResult
$Res call({
 int? workspace
});




}
/// @nodoc
class _$Request_ToggleTilingCopyWithImpl<$Res>
    implements $Request_ToggleTilingCopyWith<$Res> {
  _$Request_ToggleTilingCopyWithImpl(this._self, this._then);

  final Request_ToggleTiling _self;
  final $Res Function(Request_ToggleTiling) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? workspace = freezed,}) {
  return _then(Request_ToggleTiling(
workspace: freezed == workspace ? _self.workspace : workspace // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class Request_Launch extends Request {
  const Request_Launch({required this.command}): super._();
  

 final  String command;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_LaunchCopyWith<Request_Launch> get copyWith => _$Request_LaunchCopyWithImpl<Request_Launch>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Launch&&(identical(other.command, command) || other.command == command));
}


@override
int get hashCode => Object.hash(runtimeType,command);

@override
String toString() {
  return 'Request.launch(command: $command)';
}


}

/// @nodoc
abstract mixin class $Request_LaunchCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_LaunchCopyWith(Request_Launch value, $Res Function(Request_Launch) _then) = _$Request_LaunchCopyWithImpl;
@useResult
$Res call({
 String command
});




}
/// @nodoc
class _$Request_LaunchCopyWithImpl<$Res>
    implements $Request_LaunchCopyWith<$Res> {
  _$Request_LaunchCopyWithImpl(this._self, this._then);

  final Request_Launch _self;
  final $Res Function(Request_Launch) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? command = null,}) {
  return _then(Request_Launch(
command: null == command ? _self.command : command // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_Screenshot extends Request {
  const Request_Screenshot({this.path, this.region, this.window}): super._();
  

 final  String? path;
 final  Rect? region;
 final  int? window;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_ScreenshotCopyWith<Request_Screenshot> get copyWith => _$Request_ScreenshotCopyWithImpl<Request_Screenshot>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Screenshot&&(identical(other.path, path) || other.path == path)&&(identical(other.region, region) || other.region == region)&&(identical(other.window, window) || other.window == window));
}


@override
int get hashCode => Object.hash(runtimeType,path,region,window);

@override
String toString() {
  return 'Request.screenshot(path: $path, region: $region, window: $window)';
}


}

/// @nodoc
abstract mixin class $Request_ScreenshotCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_ScreenshotCopyWith(Request_Screenshot value, $Res Function(Request_Screenshot) _then) = _$Request_ScreenshotCopyWithImpl;
@useResult
$Res call({
 String? path, Rect? region, int? window
});




}
/// @nodoc
class _$Request_ScreenshotCopyWithImpl<$Res>
    implements $Request_ScreenshotCopyWith<$Res> {
  _$Request_ScreenshotCopyWithImpl(this._self, this._then);

  final Request_Screenshot _self;
  final $Res Function(Request_Screenshot) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? path = freezed,Object? region = freezed,Object? window = freezed,}) {
  return _then(Request_Screenshot(
path: freezed == path ? _self.path : path // ignore: cast_nullable_to_non_nullable
as String?,region: freezed == region ? _self.region : region // ignore: cast_nullable_to_non_nullable
as Rect?,window: freezed == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class Request_SetWallpaper extends Request {
  const Request_SetWallpaper({required this.path}): super._();
  

 final  String path;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetWallpaperCopyWith<Request_SetWallpaper> get copyWith => _$Request_SetWallpaperCopyWithImpl<Request_SetWallpaper>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetWallpaper&&(identical(other.path, path) || other.path == path));
}


@override
int get hashCode => Object.hash(runtimeType,path);

@override
String toString() {
  return 'Request.setWallpaper(path: $path)';
}


}

/// @nodoc
abstract mixin class $Request_SetWallpaperCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetWallpaperCopyWith(Request_SetWallpaper value, $Res Function(Request_SetWallpaper) _then) = _$Request_SetWallpaperCopyWithImpl;
@useResult
$Res call({
 String path
});




}
/// @nodoc
class _$Request_SetWallpaperCopyWithImpl<$Res>
    implements $Request_SetWallpaperCopyWith<$Res> {
  _$Request_SetWallpaperCopyWithImpl(this._self, this._then);

  final Request_SetWallpaper _self;
  final $Res Function(Request_SetWallpaper) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? path = null,}) {
  return _then(Request_SetWallpaper(
path: null == path ? _self.path : path // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_WindowSwitcher extends Request {
  const Request_WindowSwitcher({required this.show_}): super._();
  

 final  bool show_;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WindowSwitcherCopyWith<Request_WindowSwitcher> get copyWith => _$Request_WindowSwitcherCopyWithImpl<Request_WindowSwitcher>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WindowSwitcher&&(identical(other.show_, show_) || other.show_ == show_));
}


@override
int get hashCode => Object.hash(runtimeType,show_);

@override
String toString() {
  return 'Request.windowSwitcher(show_: $show_)';
}


}

/// @nodoc
abstract mixin class $Request_WindowSwitcherCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WindowSwitcherCopyWith(Request_WindowSwitcher value, $Res Function(Request_WindowSwitcher) _then) = _$Request_WindowSwitcherCopyWithImpl;
@useResult
$Res call({
 bool show_
});




}
/// @nodoc
class _$Request_WindowSwitcherCopyWithImpl<$Res>
    implements $Request_WindowSwitcherCopyWith<$Res> {
  _$Request_WindowSwitcherCopyWithImpl(this._self, this._then);

  final Request_WindowSwitcher _self;
  final $Res Function(Request_WindowSwitcher) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? show_ = null,}) {
  return _then(Request_WindowSwitcher(
show_: null == show_ ? _self.show_ : show_ // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_Lock extends Request {
  const Request_Lock(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Lock);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.lock()';
}


}




/// @nodoc


class Request_DockTargets extends Request {
  const Request_DockTargets({required final  List<DockTarget> targets}): _targets = targets,super._();
  

 final  List<DockTarget> _targets;
 List<DockTarget> get targets {
  if (_targets is EqualUnmodifiableListView) return _targets;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_targets);
}


/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_DockTargetsCopyWith<Request_DockTargets> get copyWith => _$Request_DockTargetsCopyWithImpl<Request_DockTargets>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_DockTargets&&const DeepCollectionEquality().equals(other._targets, _targets));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_targets));

@override
String toString() {
  return 'Request.dockTargets(targets: $targets)';
}


}

/// @nodoc
abstract mixin class $Request_DockTargetsCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_DockTargetsCopyWith(Request_DockTargets value, $Res Function(Request_DockTargets) _then) = _$Request_DockTargetsCopyWithImpl;
@useResult
$Res call({
 List<DockTarget> targets
});




}
/// @nodoc
class _$Request_DockTargetsCopyWithImpl<$Res>
    implements $Request_DockTargetsCopyWith<$Res> {
  _$Request_DockTargetsCopyWithImpl(this._self, this._then);

  final Request_DockTargets _self;
  final $Res Function(Request_DockTargets) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? targets = null,}) {
  return _then(Request_DockTargets(
targets: null == targets ? _self._targets : targets // ignore: cast_nullable_to_non_nullable
as List<DockTarget>,
  ));
}


}

/// @nodoc


class Request_Panes extends Request {
  const Request_Panes({required this.seq, required final  List<GlassPane> panes}): _panes = panes,super._();
  

 final  BigInt seq;
 final  List<GlassPane> _panes;
 List<GlassPane> get panes {
  if (_panes is EqualUnmodifiableListView) return _panes;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_panes);
}


/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_PanesCopyWith<Request_Panes> get copyWith => _$Request_PanesCopyWithImpl<Request_Panes>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Panes&&(identical(other.seq, seq) || other.seq == seq)&&const DeepCollectionEquality().equals(other._panes, _panes));
}


@override
int get hashCode => Object.hash(runtimeType,seq,const DeepCollectionEquality().hash(_panes));

@override
String toString() {
  return 'Request.panes(seq: $seq, panes: $panes)';
}


}

/// @nodoc
abstract mixin class $Request_PanesCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_PanesCopyWith(Request_Panes value, $Res Function(Request_Panes) _then) = _$Request_PanesCopyWithImpl;
@useResult
$Res call({
 BigInt seq, List<GlassPane> panes
});




}
/// @nodoc
class _$Request_PanesCopyWithImpl<$Res>
    implements $Request_PanesCopyWith<$Res> {
  _$Request_PanesCopyWithImpl(this._self, this._then);

  final Request_Panes _self;
  final $Res Function(Request_Panes) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? seq = null,Object? panes = null,}) {
  return _then(Request_Panes(
seq: null == seq ? _self.seq : seq // ignore: cast_nullable_to_non_nullable
as BigInt,panes: null == panes ? _self._panes : panes // ignore: cast_nullable_to_non_nullable
as List<GlassPane>,
  ));
}


}

/// @nodoc


class Request_Lid extends Request {
  const Request_Lid({required this.closed}): super._();
  

 final  bool closed;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_LidCopyWith<Request_Lid> get copyWith => _$Request_LidCopyWithImpl<Request_Lid>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Lid&&(identical(other.closed, closed) || other.closed == closed));
}


@override
int get hashCode => Object.hash(runtimeType,closed);

@override
String toString() {
  return 'Request.lid(closed: $closed)';
}


}

/// @nodoc
abstract mixin class $Request_LidCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_LidCopyWith(Request_Lid value, $Res Function(Request_Lid) _then) = _$Request_LidCopyWithImpl;
@useResult
$Res call({
 bool closed
});




}
/// @nodoc
class _$Request_LidCopyWithImpl<$Res>
    implements $Request_LidCopyWith<$Res> {
  _$Request_LidCopyWithImpl(this._self, this._then);

  final Request_Lid _self;
  final $Res Function(Request_Lid) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? closed = null,}) {
  return _then(Request_Lid(
closed: null == closed ? _self.closed : closed // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_OnBattery extends Request {
  const Request_OnBattery({required this.onBattery}): super._();
  

 final  bool onBattery;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_OnBatteryCopyWith<Request_OnBattery> get copyWith => _$Request_OnBatteryCopyWithImpl<Request_OnBattery>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_OnBattery&&(identical(other.onBattery, onBattery) || other.onBattery == onBattery));
}


@override
int get hashCode => Object.hash(runtimeType,onBattery);

@override
String toString() {
  return 'Request.onBattery(onBattery: $onBattery)';
}


}

/// @nodoc
abstract mixin class $Request_OnBatteryCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_OnBatteryCopyWith(Request_OnBattery value, $Res Function(Request_OnBattery) _then) = _$Request_OnBatteryCopyWithImpl;
@useResult
$Res call({
 bool onBattery
});




}
/// @nodoc
class _$Request_OnBatteryCopyWithImpl<$Res>
    implements $Request_OnBatteryCopyWith<$Res> {
  _$Request_OnBatteryCopyWithImpl(this._self, this._then);

  final Request_OnBattery _self;
  final $Res Function(Request_OnBattery) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? onBattery = null,}) {
  return _then(Request_OnBattery(
onBattery: null == onBattery ? _self.onBattery : onBattery // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_SetKeepAwake extends Request {
  const Request_SetKeepAwake({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetKeepAwakeCopyWith<Request_SetKeepAwake> get copyWith => _$Request_SetKeepAwakeCopyWithImpl<Request_SetKeepAwake>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetKeepAwake&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.setKeepAwake(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_SetKeepAwakeCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetKeepAwakeCopyWith(Request_SetKeepAwake value, $Res Function(Request_SetKeepAwake) _then) = _$Request_SetKeepAwakeCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_SetKeepAwakeCopyWithImpl<$Res>
    implements $Request_SetKeepAwakeCopyWith<$Res> {
  _$Request_SetKeepAwakeCopyWithImpl(this._self, this._then);

  final Request_SetKeepAwake _self;
  final $Res Function(Request_SetKeepAwake) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_SetKeepAwake(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_ReloadConfig extends Request {
  const Request_ReloadConfig(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ReloadConfig);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.reloadConfig()';
}


}




/// @nodoc


class Request_Quit extends Request {
  const Request_Quit(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Quit);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.quit()';
}


}




/// @nodoc


class Request_TestPointer extends Request {
  const Request_TestPointer({required this.x, required this.y}): super._();
  

 final  double x;
 final  double y;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_TestPointerCopyWith<Request_TestPointer> get copyWith => _$Request_TestPointerCopyWithImpl<Request_TestPointer>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_TestPointer&&(identical(other.x, x) || other.x == x)&&(identical(other.y, y) || other.y == y));
}


@override
int get hashCode => Object.hash(runtimeType,x,y);

@override
String toString() {
  return 'Request.testPointer(x: $x, y: $y)';
}


}

/// @nodoc
abstract mixin class $Request_TestPointerCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_TestPointerCopyWith(Request_TestPointer value, $Res Function(Request_TestPointer) _then) = _$Request_TestPointerCopyWithImpl;
@useResult
$Res call({
 double x, double y
});




}
/// @nodoc
class _$Request_TestPointerCopyWithImpl<$Res>
    implements $Request_TestPointerCopyWith<$Res> {
  _$Request_TestPointerCopyWithImpl(this._self, this._then);

  final Request_TestPointer _self;
  final $Res Function(Request_TestPointer) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? x = null,Object? y = null,}) {
  return _then(Request_TestPointer(
x: null == x ? _self.x : x // ignore: cast_nullable_to_non_nullable
as double,y: null == y ? _self.y : y // ignore: cast_nullable_to_non_nullable
as double,
  ));
}


}

/// @nodoc


class Request_TestButton extends Request {
  const Request_TestButton({required this.press, required this.right}): super._();
  

 final  bool press;
 final  bool right;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_TestButtonCopyWith<Request_TestButton> get copyWith => _$Request_TestButtonCopyWithImpl<Request_TestButton>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_TestButton&&(identical(other.press, press) || other.press == press)&&(identical(other.right, right) || other.right == right));
}


@override
int get hashCode => Object.hash(runtimeType,press,right);

@override
String toString() {
  return 'Request.testButton(press: $press, right: $right)';
}


}

/// @nodoc
abstract mixin class $Request_TestButtonCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_TestButtonCopyWith(Request_TestButton value, $Res Function(Request_TestButton) _then) = _$Request_TestButtonCopyWithImpl;
@useResult
$Res call({
 bool press, bool right
});




}
/// @nodoc
class _$Request_TestButtonCopyWithImpl<$Res>
    implements $Request_TestButtonCopyWith<$Res> {
  _$Request_TestButtonCopyWithImpl(this._self, this._then);

  final Request_TestButton _self;
  final $Res Function(Request_TestButton) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? press = null,Object? right = null,}) {
  return _then(Request_TestButton(
press: null == press ? _self.press : press // ignore: cast_nullable_to_non_nullable
as bool,right: null == right ? _self.right : right // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_TestKey extends Request {
  const Request_TestKey({required this.code}): super._();
  

 final  int code;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_TestKeyCopyWith<Request_TestKey> get copyWith => _$Request_TestKeyCopyWithImpl<Request_TestKey>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_TestKey&&(identical(other.code, code) || other.code == code));
}


@override
int get hashCode => Object.hash(runtimeType,code);

@override
String toString() {
  return 'Request.testKey(code: $code)';
}


}

/// @nodoc
abstract mixin class $Request_TestKeyCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_TestKeyCopyWith(Request_TestKey value, $Res Function(Request_TestKey) _then) = _$Request_TestKeyCopyWithImpl;
@useResult
$Res call({
 int code
});




}
/// @nodoc
class _$Request_TestKeyCopyWithImpl<$Res>
    implements $Request_TestKeyCopyWith<$Res> {
  _$Request_TestKeyCopyWithImpl(this._self, this._then);

  final Request_TestKey _self;
  final $Res Function(Request_TestKey) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? code = null,}) {
  return _then(Request_TestKey(
code: null == code ? _self.code : code // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_TestOutputSize extends Request {
  const Request_TestOutputSize({required this.width, required this.height}): super._();
  

 final  int width;
 final  int height;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_TestOutputSizeCopyWith<Request_TestOutputSize> get copyWith => _$Request_TestOutputSizeCopyWithImpl<Request_TestOutputSize>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_TestOutputSize&&(identical(other.width, width) || other.width == width)&&(identical(other.height, height) || other.height == height));
}


@override
int get hashCode => Object.hash(runtimeType,width,height);

@override
String toString() {
  return 'Request.testOutputSize(width: $width, height: $height)';
}


}

/// @nodoc
abstract mixin class $Request_TestOutputSizeCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_TestOutputSizeCopyWith(Request_TestOutputSize value, $Res Function(Request_TestOutputSize) _then) = _$Request_TestOutputSizeCopyWithImpl;
@useResult
$Res call({
 int width, int height
});




}
/// @nodoc
class _$Request_TestOutputSizeCopyWithImpl<$Res>
    implements $Request_TestOutputSizeCopyWith<$Res> {
  _$Request_TestOutputSizeCopyWithImpl(this._self, this._then);

  final Request_TestOutputSize _self;
  final $Res Function(Request_TestOutputSize) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? width = null,Object? height = null,}) {
  return _then(Request_TestOutputSize(
width: null == width ? _self.width : width // ignore: cast_nullable_to_non_nullable
as int,height: null == height ? _self.height : height // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_DaemonState extends Request {
  const Request_DaemonState(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_DaemonState);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.daemonState()';
}


}




/// @nodoc


class Request_SetVolume extends Request {
  const Request_SetVolume({required this.percent}): super._();
  

 final  int percent;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetVolumeCopyWith<Request_SetVolume> get copyWith => _$Request_SetVolumeCopyWithImpl<Request_SetVolume>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetVolume&&(identical(other.percent, percent) || other.percent == percent));
}


@override
int get hashCode => Object.hash(runtimeType,percent);

@override
String toString() {
  return 'Request.setVolume(percent: $percent)';
}


}

/// @nodoc
abstract mixin class $Request_SetVolumeCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetVolumeCopyWith(Request_SetVolume value, $Res Function(Request_SetVolume) _then) = _$Request_SetVolumeCopyWithImpl;
@useResult
$Res call({
 int percent
});




}
/// @nodoc
class _$Request_SetVolumeCopyWithImpl<$Res>
    implements $Request_SetVolumeCopyWith<$Res> {
  _$Request_SetVolumeCopyWithImpl(this._self, this._then);

  final Request_SetVolume _self;
  final $Res Function(Request_SetVolume) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? percent = null,}) {
  return _then(Request_SetVolume(
percent: null == percent ? _self.percent : percent // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_SetMuted extends Request {
  const Request_SetMuted({required this.muted}): super._();
  

 final  bool muted;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetMutedCopyWith<Request_SetMuted> get copyWith => _$Request_SetMutedCopyWithImpl<Request_SetMuted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetMuted&&(identical(other.muted, muted) || other.muted == muted));
}


@override
int get hashCode => Object.hash(runtimeType,muted);

@override
String toString() {
  return 'Request.setMuted(muted: $muted)';
}


}

/// @nodoc
abstract mixin class $Request_SetMutedCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetMutedCopyWith(Request_SetMuted value, $Res Function(Request_SetMuted) _then) = _$Request_SetMutedCopyWithImpl;
@useResult
$Res call({
 bool muted
});




}
/// @nodoc
class _$Request_SetMutedCopyWithImpl<$Res>
    implements $Request_SetMutedCopyWith<$Res> {
  _$Request_SetMutedCopyWithImpl(this._self, this._then);

  final Request_SetMuted _self;
  final $Res Function(Request_SetMuted) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? muted = null,}) {
  return _then(Request_SetMuted(
muted: null == muted ? _self.muted : muted // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_ChangeVolume extends Request {
  const Request_ChangeVolume({required this.delta}): super._();
  

 final  int delta;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_ChangeVolumeCopyWith<Request_ChangeVolume> get copyWith => _$Request_ChangeVolumeCopyWithImpl<Request_ChangeVolume>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ChangeVolume&&(identical(other.delta, delta) || other.delta == delta));
}


@override
int get hashCode => Object.hash(runtimeType,delta);

@override
String toString() {
  return 'Request.changeVolume(delta: $delta)';
}


}

/// @nodoc
abstract mixin class $Request_ChangeVolumeCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_ChangeVolumeCopyWith(Request_ChangeVolume value, $Res Function(Request_ChangeVolume) _then) = _$Request_ChangeVolumeCopyWithImpl;
@useResult
$Res call({
 int delta
});




}
/// @nodoc
class _$Request_ChangeVolumeCopyWithImpl<$Res>
    implements $Request_ChangeVolumeCopyWith<$Res> {
  _$Request_ChangeVolumeCopyWithImpl(this._self, this._then);

  final Request_ChangeVolume _self;
  final $Res Function(Request_ChangeVolume) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? delta = null,}) {
  return _then(Request_ChangeVolume(
delta: null == delta ? _self.delta : delta // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_ToggleMute extends Request {
  const Request_ToggleMute(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ToggleMute);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.toggleMute()';
}


}




/// @nodoc


class Request_ToggleMicMute extends Request {
  const Request_ToggleMicMute(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ToggleMicMute);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.toggleMicMute()';
}


}




/// @nodoc


class Request_ChangeBrightness extends Request {
  const Request_ChangeBrightness({required this.delta}): super._();
  

 final  int delta;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_ChangeBrightnessCopyWith<Request_ChangeBrightness> get copyWith => _$Request_ChangeBrightnessCopyWithImpl<Request_ChangeBrightness>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_ChangeBrightness&&(identical(other.delta, delta) || other.delta == delta));
}


@override
int get hashCode => Object.hash(runtimeType,delta);

@override
String toString() {
  return 'Request.changeBrightness(delta: $delta)';
}


}

/// @nodoc
abstract mixin class $Request_ChangeBrightnessCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_ChangeBrightnessCopyWith(Request_ChangeBrightness value, $Res Function(Request_ChangeBrightness) _then) = _$Request_ChangeBrightnessCopyWithImpl;
@useResult
$Res call({
 int delta
});




}
/// @nodoc
class _$Request_ChangeBrightnessCopyWithImpl<$Res>
    implements $Request_ChangeBrightnessCopyWith<$Res> {
  _$Request_ChangeBrightnessCopyWithImpl(this._self, this._then);

  final Request_ChangeBrightness _self;
  final $Res Function(Request_ChangeBrightness) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? delta = null,}) {
  return _then(Request_ChangeBrightness(
delta: null == delta ? _self.delta : delta // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_SetMicMuted extends Request {
  const Request_SetMicMuted({required this.muted}): super._();
  

 final  bool muted;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetMicMutedCopyWith<Request_SetMicMuted> get copyWith => _$Request_SetMicMutedCopyWithImpl<Request_SetMicMuted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetMicMuted&&(identical(other.muted, muted) || other.muted == muted));
}


@override
int get hashCode => Object.hash(runtimeType,muted);

@override
String toString() {
  return 'Request.setMicMuted(muted: $muted)';
}


}

/// @nodoc
abstract mixin class $Request_SetMicMutedCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetMicMutedCopyWith(Request_SetMicMuted value, $Res Function(Request_SetMicMuted) _then) = _$Request_SetMicMutedCopyWithImpl;
@useResult
$Res call({
 bool muted
});




}
/// @nodoc
class _$Request_SetMicMutedCopyWithImpl<$Res>
    implements $Request_SetMicMutedCopyWith<$Res> {
  _$Request_SetMicMutedCopyWithImpl(this._self, this._then);

  final Request_SetMicMuted _self;
  final $Res Function(Request_SetMicMuted) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? muted = null,}) {
  return _then(Request_SetMicMuted(
muted: null == muted ? _self.muted : muted // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_SetDefaultSink extends Request {
  const Request_SetDefaultSink({required this.name}): super._();
  

 final  String name;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetDefaultSinkCopyWith<Request_SetDefaultSink> get copyWith => _$Request_SetDefaultSinkCopyWithImpl<Request_SetDefaultSink>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetDefaultSink&&(identical(other.name, name) || other.name == name));
}


@override
int get hashCode => Object.hash(runtimeType,name);

@override
String toString() {
  return 'Request.setDefaultSink(name: $name)';
}


}

/// @nodoc
abstract mixin class $Request_SetDefaultSinkCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetDefaultSinkCopyWith(Request_SetDefaultSink value, $Res Function(Request_SetDefaultSink) _then) = _$Request_SetDefaultSinkCopyWithImpl;
@useResult
$Res call({
 String name
});




}
/// @nodoc
class _$Request_SetDefaultSinkCopyWithImpl<$Res>
    implements $Request_SetDefaultSinkCopyWith<$Res> {
  _$Request_SetDefaultSinkCopyWithImpl(this._self, this._then);

  final Request_SetDefaultSink _self;
  final $Res Function(Request_SetDefaultSink) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,}) {
  return _then(Request_SetDefaultSink(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_SetBrightness extends Request {
  const Request_SetBrightness({required this.percent}): super._();
  

 final  int percent;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetBrightnessCopyWith<Request_SetBrightness> get copyWith => _$Request_SetBrightnessCopyWithImpl<Request_SetBrightness>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetBrightness&&(identical(other.percent, percent) || other.percent == percent));
}


@override
int get hashCode => Object.hash(runtimeType,percent);

@override
String toString() {
  return 'Request.setBrightness(percent: $percent)';
}


}

/// @nodoc
abstract mixin class $Request_SetBrightnessCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetBrightnessCopyWith(Request_SetBrightness value, $Res Function(Request_SetBrightness) _then) = _$Request_SetBrightnessCopyWithImpl;
@useResult
$Res call({
 int percent
});




}
/// @nodoc
class _$Request_SetBrightnessCopyWithImpl<$Res>
    implements $Request_SetBrightnessCopyWith<$Res> {
  _$Request_SetBrightnessCopyWithImpl(this._self, this._then);

  final Request_SetBrightness _self;
  final $Res Function(Request_SetBrightness) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? percent = null,}) {
  return _then(Request_SetBrightness(
percent: null == percent ? _self.percent : percent // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_SetPowerProfile extends Request {
  const Request_SetPowerProfile({required this.profile}): super._();
  

 final  String profile;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetPowerProfileCopyWith<Request_SetPowerProfile> get copyWith => _$Request_SetPowerProfileCopyWithImpl<Request_SetPowerProfile>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetPowerProfile&&(identical(other.profile, profile) || other.profile == profile));
}


@override
int get hashCode => Object.hash(runtimeType,profile);

@override
String toString() {
  return 'Request.setPowerProfile(profile: $profile)';
}


}

/// @nodoc
abstract mixin class $Request_SetPowerProfileCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetPowerProfileCopyWith(Request_SetPowerProfile value, $Res Function(Request_SetPowerProfile) _then) = _$Request_SetPowerProfileCopyWithImpl;
@useResult
$Res call({
 String profile
});




}
/// @nodoc
class _$Request_SetPowerProfileCopyWithImpl<$Res>
    implements $Request_SetPowerProfileCopyWith<$Res> {
  _$Request_SetPowerProfileCopyWithImpl(this._self, this._then);

  final Request_SetPowerProfile _self;
  final $Res Function(Request_SetPowerProfile) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? profile = null,}) {
  return _then(Request_SetPowerProfile(
profile: null == profile ? _self.profile : profile // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_SetThermalProfile extends Request {
  const Request_SetThermalProfile({required this.profile}): super._();
  

 final  String profile;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetThermalProfileCopyWith<Request_SetThermalProfile> get copyWith => _$Request_SetThermalProfileCopyWithImpl<Request_SetThermalProfile>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetThermalProfile&&(identical(other.profile, profile) || other.profile == profile));
}


@override
int get hashCode => Object.hash(runtimeType,profile);

@override
String toString() {
  return 'Request.setThermalProfile(profile: $profile)';
}


}

/// @nodoc
abstract mixin class $Request_SetThermalProfileCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetThermalProfileCopyWith(Request_SetThermalProfile value, $Res Function(Request_SetThermalProfile) _then) = _$Request_SetThermalProfileCopyWithImpl;
@useResult
$Res call({
 String profile
});




}
/// @nodoc
class _$Request_SetThermalProfileCopyWithImpl<$Res>
    implements $Request_SetThermalProfileCopyWith<$Res> {
  _$Request_SetThermalProfileCopyWithImpl(this._self, this._then);

  final Request_SetThermalProfile _self;
  final $Res Function(Request_SetThermalProfile) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? profile = null,}) {
  return _then(Request_SetThermalProfile(
profile: null == profile ? _self.profile : profile // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_SetWifi extends Request {
  const Request_SetWifi({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetWifiCopyWith<Request_SetWifi> get copyWith => _$Request_SetWifiCopyWithImpl<Request_SetWifi>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetWifi&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.setWifi(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_SetWifiCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetWifiCopyWith(Request_SetWifi value, $Res Function(Request_SetWifi) _then) = _$Request_SetWifiCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_SetWifiCopyWithImpl<$Res>
    implements $Request_SetWifiCopyWith<$Res> {
  _$Request_SetWifiCopyWithImpl(this._self, this._then);

  final Request_SetWifi _self;
  final $Res Function(Request_SetWifi) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_SetWifi(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_WifiConnect extends Request {
  const Request_WifiConnect({required this.ssid, this.password}): super._();
  

 final  String ssid;
 final  String? password;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WifiConnectCopyWith<Request_WifiConnect> get copyWith => _$Request_WifiConnectCopyWithImpl<Request_WifiConnect>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WifiConnect&&(identical(other.ssid, ssid) || other.ssid == ssid)&&(identical(other.password, password) || other.password == password));
}


@override
int get hashCode => Object.hash(runtimeType,ssid,password);

@override
String toString() {
  return 'Request.wifiConnect(ssid: $ssid, password: $password)';
}


}

/// @nodoc
abstract mixin class $Request_WifiConnectCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WifiConnectCopyWith(Request_WifiConnect value, $Res Function(Request_WifiConnect) _then) = _$Request_WifiConnectCopyWithImpl;
@useResult
$Res call({
 String ssid, String? password
});




}
/// @nodoc
class _$Request_WifiConnectCopyWithImpl<$Res>
    implements $Request_WifiConnectCopyWith<$Res> {
  _$Request_WifiConnectCopyWithImpl(this._self, this._then);

  final Request_WifiConnect _self;
  final $Res Function(Request_WifiConnect) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? ssid = null,Object? password = freezed,}) {
  return _then(Request_WifiConnect(
ssid: null == ssid ? _self.ssid : ssid // ignore: cast_nullable_to_non_nullable
as String,password: freezed == password ? _self.password : password // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class Request_WifiScan extends Request {
  const Request_WifiScan(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WifiScan);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.wifiScan()';
}


}




/// @nodoc


class Request_SetBluetooth extends Request {
  const Request_SetBluetooth({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetBluetoothCopyWith<Request_SetBluetooth> get copyWith => _$Request_SetBluetoothCopyWithImpl<Request_SetBluetooth>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetBluetooth&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.setBluetooth(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_SetBluetoothCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetBluetoothCopyWith(Request_SetBluetooth value, $Res Function(Request_SetBluetooth) _then) = _$Request_SetBluetoothCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_SetBluetoothCopyWithImpl<$Res>
    implements $Request_SetBluetoothCopyWith<$Res> {
  _$Request_SetBluetoothCopyWithImpl(this._self, this._then);

  final Request_SetBluetooth _self;
  final $Res Function(Request_SetBluetooth) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_SetBluetooth(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_BluetoothConnect extends Request {
  const Request_BluetoothConnect({required this.address, required this.connect}): super._();
  

 final  String address;
 final  bool connect;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothConnectCopyWith<Request_BluetoothConnect> get copyWith => _$Request_BluetoothConnectCopyWithImpl<Request_BluetoothConnect>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothConnect&&(identical(other.address, address) || other.address == address)&&(identical(other.connect, connect) || other.connect == connect));
}


@override
int get hashCode => Object.hash(runtimeType,address,connect);

@override
String toString() {
  return 'Request.bluetoothConnect(address: $address, connect: $connect)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothConnectCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothConnectCopyWith(Request_BluetoothConnect value, $Res Function(Request_BluetoothConnect) _then) = _$Request_BluetoothConnectCopyWithImpl;
@useResult
$Res call({
 String address, bool connect
});




}
/// @nodoc
class _$Request_BluetoothConnectCopyWithImpl<$Res>
    implements $Request_BluetoothConnectCopyWith<$Res> {
  _$Request_BluetoothConnectCopyWithImpl(this._self, this._then);

  final Request_BluetoothConnect _self;
  final $Res Function(Request_BluetoothConnect) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? address = null,Object? connect = null,}) {
  return _then(Request_BluetoothConnect(
address: null == address ? _self.address : address // ignore: cast_nullable_to_non_nullable
as String,connect: null == connect ? _self.connect : connect // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_BluetoothScan extends Request {
  const Request_BluetoothScan({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothScanCopyWith<Request_BluetoothScan> get copyWith => _$Request_BluetoothScanCopyWithImpl<Request_BluetoothScan>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothScan&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.bluetoothScan(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothScanCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothScanCopyWith(Request_BluetoothScan value, $Res Function(Request_BluetoothScan) _then) = _$Request_BluetoothScanCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_BluetoothScanCopyWithImpl<$Res>
    implements $Request_BluetoothScanCopyWith<$Res> {
  _$Request_BluetoothScanCopyWithImpl(this._self, this._then);

  final Request_BluetoothScan _self;
  final $Res Function(Request_BluetoothScan) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_BluetoothScan(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_BluetoothPair extends Request {
  const Request_BluetoothPair({required this.address}): super._();
  

 final  String address;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothPairCopyWith<Request_BluetoothPair> get copyWith => _$Request_BluetoothPairCopyWithImpl<Request_BluetoothPair>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothPair&&(identical(other.address, address) || other.address == address));
}


@override
int get hashCode => Object.hash(runtimeType,address);

@override
String toString() {
  return 'Request.bluetoothPair(address: $address)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothPairCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothPairCopyWith(Request_BluetoothPair value, $Res Function(Request_BluetoothPair) _then) = _$Request_BluetoothPairCopyWithImpl;
@useResult
$Res call({
 String address
});




}
/// @nodoc
class _$Request_BluetoothPairCopyWithImpl<$Res>
    implements $Request_BluetoothPairCopyWith<$Res> {
  _$Request_BluetoothPairCopyWithImpl(this._self, this._then);

  final Request_BluetoothPair _self;
  final $Res Function(Request_BluetoothPair) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? address = null,}) {
  return _then(Request_BluetoothPair(
address: null == address ? _self.address : address // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_BluetoothForget extends Request {
  const Request_BluetoothForget({required this.address}): super._();
  

 final  String address;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothForgetCopyWith<Request_BluetoothForget> get copyWith => _$Request_BluetoothForgetCopyWithImpl<Request_BluetoothForget>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothForget&&(identical(other.address, address) || other.address == address));
}


@override
int get hashCode => Object.hash(runtimeType,address);

@override
String toString() {
  return 'Request.bluetoothForget(address: $address)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothForgetCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothForgetCopyWith(Request_BluetoothForget value, $Res Function(Request_BluetoothForget) _then) = _$Request_BluetoothForgetCopyWithImpl;
@useResult
$Res call({
 String address
});




}
/// @nodoc
class _$Request_BluetoothForgetCopyWithImpl<$Res>
    implements $Request_BluetoothForgetCopyWith<$Res> {
  _$Request_BluetoothForgetCopyWithImpl(this._self, this._then);

  final Request_BluetoothForget _self;
  final $Res Function(Request_BluetoothForget) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? address = null,}) {
  return _then(Request_BluetoothForget(
address: null == address ? _self.address : address // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_BluetoothTrust extends Request {
  const Request_BluetoothTrust({required this.address, required this.trusted}): super._();
  

 final  String address;
 final  bool trusted;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothTrustCopyWith<Request_BluetoothTrust> get copyWith => _$Request_BluetoothTrustCopyWithImpl<Request_BluetoothTrust>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothTrust&&(identical(other.address, address) || other.address == address)&&(identical(other.trusted, trusted) || other.trusted == trusted));
}


@override
int get hashCode => Object.hash(runtimeType,address,trusted);

@override
String toString() {
  return 'Request.bluetoothTrust(address: $address, trusted: $trusted)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothTrustCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothTrustCopyWith(Request_BluetoothTrust value, $Res Function(Request_BluetoothTrust) _then) = _$Request_BluetoothTrustCopyWithImpl;
@useResult
$Res call({
 String address, bool trusted
});




}
/// @nodoc
class _$Request_BluetoothTrustCopyWithImpl<$Res>
    implements $Request_BluetoothTrustCopyWith<$Res> {
  _$Request_BluetoothTrustCopyWithImpl(this._self, this._then);

  final Request_BluetoothTrust _self;
  final $Res Function(Request_BluetoothTrust) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? address = null,Object? trusted = null,}) {
  return _then(Request_BluetoothTrust(
address: null == address ? _self.address : address // ignore: cast_nullable_to_non_nullable
as String,trusted: null == trusted ? _self.trusted : trusted // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_BluetoothDiscoverable extends Request {
  const Request_BluetoothDiscoverable({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothDiscoverableCopyWith<Request_BluetoothDiscoverable> get copyWith => _$Request_BluetoothDiscoverableCopyWithImpl<Request_BluetoothDiscoverable>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothDiscoverable&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.bluetoothDiscoverable(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothDiscoverableCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothDiscoverableCopyWith(Request_BluetoothDiscoverable value, $Res Function(Request_BluetoothDiscoverable) _then) = _$Request_BluetoothDiscoverableCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_BluetoothDiscoverableCopyWithImpl<$Res>
    implements $Request_BluetoothDiscoverableCopyWith<$Res> {
  _$Request_BluetoothDiscoverableCopyWithImpl(this._self, this._then);

  final Request_BluetoothDiscoverable _self;
  final $Res Function(Request_BluetoothDiscoverable) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_BluetoothDiscoverable(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_BluetoothRename extends Request {
  const Request_BluetoothRename({required this.alias}): super._();
  

 final  String alias;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_BluetoothRenameCopyWith<Request_BluetoothRename> get copyWith => _$Request_BluetoothRenameCopyWithImpl<Request_BluetoothRename>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_BluetoothRename&&(identical(other.alias, alias) || other.alias == alias));
}


@override
int get hashCode => Object.hash(runtimeType,alias);

@override
String toString() {
  return 'Request.bluetoothRename(alias: $alias)';
}


}

/// @nodoc
abstract mixin class $Request_BluetoothRenameCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_BluetoothRenameCopyWith(Request_BluetoothRename value, $Res Function(Request_BluetoothRename) _then) = _$Request_BluetoothRenameCopyWithImpl;
@useResult
$Res call({
 String alias
});




}
/// @nodoc
class _$Request_BluetoothRenameCopyWithImpl<$Res>
    implements $Request_BluetoothRenameCopyWith<$Res> {
  _$Request_BluetoothRenameCopyWithImpl(this._self, this._then);

  final Request_BluetoothRename _self;
  final $Res Function(Request_BluetoothRename) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? alias = null,}) {
  return _then(Request_BluetoothRename(
alias: null == alias ? _self.alias : alias // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_SetDnd extends Request {
  const Request_SetDnd({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetDndCopyWith<Request_SetDnd> get copyWith => _$Request_SetDndCopyWithImpl<Request_SetDnd>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetDnd&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.setDnd(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_SetDndCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetDndCopyWith(Request_SetDnd value, $Res Function(Request_SetDnd) _then) = _$Request_SetDndCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_SetDndCopyWithImpl<$Res>
    implements $Request_SetDndCopyWith<$Res> {
  _$Request_SetDndCopyWithImpl(this._self, this._then);

  final Request_SetDnd _self;
  final $Res Function(Request_SetDnd) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_SetDnd(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_SetFocus extends Request {
  const Request_SetFocus({required this.enabled, required this.profile, this.minutes, this.untilMs}): super._();
  

 final  bool enabled;
 final  String profile;
 final  int? minutes;
 final  PlatformInt64? untilMs;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetFocusCopyWith<Request_SetFocus> get copyWith => _$Request_SetFocusCopyWithImpl<Request_SetFocus>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetFocus&&(identical(other.enabled, enabled) || other.enabled == enabled)&&(identical(other.profile, profile) || other.profile == profile)&&(identical(other.minutes, minutes) || other.minutes == minutes)&&(identical(other.untilMs, untilMs) || other.untilMs == untilMs));
}


@override
int get hashCode => Object.hash(runtimeType,enabled,profile,minutes,untilMs);

@override
String toString() {
  return 'Request.setFocus(enabled: $enabled, profile: $profile, minutes: $minutes, untilMs: $untilMs)';
}


}

/// @nodoc
abstract mixin class $Request_SetFocusCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetFocusCopyWith(Request_SetFocus value, $Res Function(Request_SetFocus) _then) = _$Request_SetFocusCopyWithImpl;
@useResult
$Res call({
 bool enabled, String profile, int? minutes, PlatformInt64? untilMs
});




}
/// @nodoc
class _$Request_SetFocusCopyWithImpl<$Res>
    implements $Request_SetFocusCopyWith<$Res> {
  _$Request_SetFocusCopyWithImpl(this._self, this._then);

  final Request_SetFocus _self;
  final $Res Function(Request_SetFocus) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,Object? profile = null,Object? minutes = freezed,Object? untilMs = freezed,}) {
  return _then(Request_SetFocus(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,profile: null == profile ? _self.profile : profile // ignore: cast_nullable_to_non_nullable
as String,minutes: freezed == minutes ? _self.minutes : minutes // ignore: cast_nullable_to_non_nullable
as int?,untilMs: freezed == untilMs ? _self.untilMs : untilMs // ignore: cast_nullable_to_non_nullable
as PlatformInt64?,
  ));
}


}

/// @nodoc


class Request_FocusRecord extends Request {
  const Request_FocusRecord(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_FocusRecord);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.focusRecord()';
}


}




/// @nodoc


class Request_FocusGate extends Request {
  const Request_FocusGate({required final  List<String> apps}): _apps = apps,super._();
  

 final  List<String> _apps;
 List<String> get apps {
  if (_apps is EqualUnmodifiableListView) return _apps;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_apps);
}


/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_FocusGateCopyWith<Request_FocusGate> get copyWith => _$Request_FocusGateCopyWithImpl<Request_FocusGate>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_FocusGate&&const DeepCollectionEquality().equals(other._apps, _apps));
}


@override
int get hashCode => Object.hash(runtimeType,const DeepCollectionEquality().hash(_apps));

@override
String toString() {
  return 'Request.focusGate(apps: $apps)';
}


}

/// @nodoc
abstract mixin class $Request_FocusGateCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_FocusGateCopyWith(Request_FocusGate value, $Res Function(Request_FocusGate) _then) = _$Request_FocusGateCopyWithImpl;
@useResult
$Res call({
 List<String> apps
});




}
/// @nodoc
class _$Request_FocusGateCopyWithImpl<$Res>
    implements $Request_FocusGateCopyWith<$Res> {
  _$Request_FocusGateCopyWithImpl(this._self, this._then);

  final Request_FocusGate _self;
  final $Res Function(Request_FocusGate) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? apps = null,}) {
  return _then(Request_FocusGate(
apps: null == apps ? _self._apps : apps // ignore: cast_nullable_to_non_nullable
as List<String>,
  ));
}


}

/// @nodoc


class Request_FocusAnswer extends Request {
  const Request_FocusAnswer({required this.window, this.open}): super._();
  

 final  int window;
 final  bool? open;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_FocusAnswerCopyWith<Request_FocusAnswer> get copyWith => _$Request_FocusAnswerCopyWithImpl<Request_FocusAnswer>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_FocusAnswer&&(identical(other.window, window) || other.window == window)&&(identical(other.open, open) || other.open == open));
}


@override
int get hashCode => Object.hash(runtimeType,window,open);

@override
String toString() {
  return 'Request.focusAnswer(window: $window, open: $open)';
}


}

/// @nodoc
abstract mixin class $Request_FocusAnswerCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_FocusAnswerCopyWith(Request_FocusAnswer value, $Res Function(Request_FocusAnswer) _then) = _$Request_FocusAnswerCopyWithImpl;
@useResult
$Res call({
 int window, bool? open
});




}
/// @nodoc
class _$Request_FocusAnswerCopyWithImpl<$Res>
    implements $Request_FocusAnswerCopyWith<$Res> {
  _$Request_FocusAnswerCopyWithImpl(this._self, this._then);

  final Request_FocusAnswer _self;
  final $Res Function(Request_FocusAnswer) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? window = null,Object? open = freezed,}) {
  return _then(Request_FocusAnswer(
window: null == window ? _self.window : window // ignore: cast_nullable_to_non_nullable
as int,open: freezed == open ? _self.open : open // ignore: cast_nullable_to_non_nullable
as bool?,
  ));
}


}

/// @nodoc


class Request_FocusClearRecord extends Request {
  const Request_FocusClearRecord(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_FocusClearRecord);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.focusClearRecord()';
}


}




/// @nodoc


class Request_SetDark extends Request {
  const Request_SetDark({required this.enabled}): super._();
  

 final  bool enabled;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_SetDarkCopyWith<Request_SetDark> get copyWith => _$Request_SetDarkCopyWithImpl<Request_SetDark>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_SetDark&&(identical(other.enabled, enabled) || other.enabled == enabled));
}


@override
int get hashCode => Object.hash(runtimeType,enabled);

@override
String toString() {
  return 'Request.setDark(enabled: $enabled)';
}


}

/// @nodoc
abstract mixin class $Request_SetDarkCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_SetDarkCopyWith(Request_SetDark value, $Res Function(Request_SetDark) _then) = _$Request_SetDarkCopyWithImpl;
@useResult
$Res call({
 bool enabled
});




}
/// @nodoc
class _$Request_SetDarkCopyWithImpl<$Res>
    implements $Request_SetDarkCopyWith<$Res> {
  _$Request_SetDarkCopyWithImpl(this._self, this._then);

  final Request_SetDark _self;
  final $Res Function(Request_SetDark) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? enabled = null,}) {
  return _then(Request_SetDark(
enabled: null == enabled ? _self.enabled : enabled // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_PlaySound extends Request {
  const Request_PlaySound({required this.id, required this.preview}): super._();
  

 final  String id;
 final  bool preview;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_PlaySoundCopyWith<Request_PlaySound> get copyWith => _$Request_PlaySoundCopyWithImpl<Request_PlaySound>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_PlaySound&&(identical(other.id, id) || other.id == id)&&(identical(other.preview, preview) || other.preview == preview));
}


@override
int get hashCode => Object.hash(runtimeType,id,preview);

@override
String toString() {
  return 'Request.playSound(id: $id, preview: $preview)';
}


}

/// @nodoc
abstract mixin class $Request_PlaySoundCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_PlaySoundCopyWith(Request_PlaySound value, $Res Function(Request_PlaySound) _then) = _$Request_PlaySoundCopyWithImpl;
@useResult
$Res call({
 String id, bool preview
});




}
/// @nodoc
class _$Request_PlaySoundCopyWithImpl<$Res>
    implements $Request_PlaySoundCopyWith<$Res> {
  _$Request_PlaySoundCopyWithImpl(this._self, this._then);

  final Request_PlaySound _self;
  final $Res Function(Request_PlaySound) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,Object? preview = null,}) {
  return _then(Request_PlaySound(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,preview: null == preview ? _self.preview : preview // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_Media extends Request {
  const Request_Media({required this.action}): super._();
  

 final  MediaAction action;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_MediaCopyWith<Request_Media> get copyWith => _$Request_MediaCopyWithImpl<Request_Media>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Media&&(identical(other.action, action) || other.action == action));
}


@override
int get hashCode => Object.hash(runtimeType,action);

@override
String toString() {
  return 'Request.media(action: $action)';
}


}

/// @nodoc
abstract mixin class $Request_MediaCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_MediaCopyWith(Request_Media value, $Res Function(Request_Media) _then) = _$Request_MediaCopyWithImpl;
@useResult
$Res call({
 MediaAction action
});




}
/// @nodoc
class _$Request_MediaCopyWithImpl<$Res>
    implements $Request_MediaCopyWith<$Res> {
  _$Request_MediaCopyWithImpl(this._self, this._then);

  final Request_Media _self;
  final $Res Function(Request_Media) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? action = null,}) {
  return _then(Request_Media(
action: null == action ? _self.action : action // ignore: cast_nullable_to_non_nullable
as MediaAction,
  ));
}


}

/// @nodoc


class Request_NotificationDismiss extends Request {
  const Request_NotificationDismiss({required this.id}): super._();
  

 final  int id;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_NotificationDismissCopyWith<Request_NotificationDismiss> get copyWith => _$Request_NotificationDismissCopyWithImpl<Request_NotificationDismiss>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_NotificationDismiss&&(identical(other.id, id) || other.id == id));
}


@override
int get hashCode => Object.hash(runtimeType,id);

@override
String toString() {
  return 'Request.notificationDismiss(id: $id)';
}


}

/// @nodoc
abstract mixin class $Request_NotificationDismissCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_NotificationDismissCopyWith(Request_NotificationDismiss value, $Res Function(Request_NotificationDismiss) _then) = _$Request_NotificationDismissCopyWithImpl;
@useResult
$Res call({
 int id
});




}
/// @nodoc
class _$Request_NotificationDismissCopyWithImpl<$Res>
    implements $Request_NotificationDismissCopyWith<$Res> {
  _$Request_NotificationDismissCopyWithImpl(this._self, this._then);

  final Request_NotificationDismiss _self;
  final $Res Function(Request_NotificationDismiss) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,}) {
  return _then(Request_NotificationDismiss(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_NotificationAction extends Request {
  const Request_NotificationAction({required this.id, required this.action}): super._();
  

 final  int id;
 final  String action;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_NotificationActionCopyWith<Request_NotificationAction> get copyWith => _$Request_NotificationActionCopyWithImpl<Request_NotificationAction>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_NotificationAction&&(identical(other.id, id) || other.id == id)&&(identical(other.action, action) || other.action == action));
}


@override
int get hashCode => Object.hash(runtimeType,id,action);

@override
String toString() {
  return 'Request.notificationAction(id: $id, action: $action)';
}


}

/// @nodoc
abstract mixin class $Request_NotificationActionCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_NotificationActionCopyWith(Request_NotificationAction value, $Res Function(Request_NotificationAction) _then) = _$Request_NotificationActionCopyWithImpl;
@useResult
$Res call({
 int id, String action
});




}
/// @nodoc
class _$Request_NotificationActionCopyWithImpl<$Res>
    implements $Request_NotificationActionCopyWith<$Res> {
  _$Request_NotificationActionCopyWithImpl(this._self, this._then);

  final Request_NotificationAction _self;
  final $Res Function(Request_NotificationAction) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,Object? action = null,}) {
  return _then(Request_NotificationAction(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as int,action: null == action ? _self.action : action // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_NotificationClearAll extends Request {
  const Request_NotificationClearAll(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_NotificationClearAll);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.notificationClearAll()';
}


}




/// @nodoc


class Request_Power extends Request {
  const Request_Power({required this.action}): super._();
  

 final  PowerAction action;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_PowerCopyWith<Request_Power> get copyWith => _$Request_PowerCopyWithImpl<Request_Power>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_Power&&(identical(other.action, action) || other.action == action));
}


@override
int get hashCode => Object.hash(runtimeType,action);

@override
String toString() {
  return 'Request.power(action: $action)';
}


}

/// @nodoc
abstract mixin class $Request_PowerCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_PowerCopyWith(Request_Power value, $Res Function(Request_Power) _then) = _$Request_PowerCopyWithImpl;
@useResult
$Res call({
 PowerAction action
});




}
/// @nodoc
class _$Request_PowerCopyWithImpl<$Res>
    implements $Request_PowerCopyWith<$Res> {
  _$Request_PowerCopyWithImpl(this._self, this._then);

  final Request_Power _self;
  final $Res Function(Request_Power) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? action = null,}) {
  return _then(Request_Power(
action: null == action ? _self.action : action // ignore: cast_nullable_to_non_nullable
as PowerAction,
  ));
}


}

/// @nodoc


class Request_WallpaperSet extends Request {
  const Request_WallpaperSet({required this.target}): super._();
  

 final  String target;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WallpaperSetCopyWith<Request_WallpaperSet> get copyWith => _$Request_WallpaperSetCopyWithImpl<Request_WallpaperSet>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperSet&&(identical(other.target, target) || other.target == target));
}


@override
int get hashCode => Object.hash(runtimeType,target);

@override
String toString() {
  return 'Request.wallpaperSet(target: $target)';
}


}

/// @nodoc
abstract mixin class $Request_WallpaperSetCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WallpaperSetCopyWith(Request_WallpaperSet value, $Res Function(Request_WallpaperSet) _then) = _$Request_WallpaperSetCopyWithImpl;
@useResult
$Res call({
 String target
});




}
/// @nodoc
class _$Request_WallpaperSetCopyWithImpl<$Res>
    implements $Request_WallpaperSetCopyWith<$Res> {
  _$Request_WallpaperSetCopyWithImpl(this._self, this._then);

  final Request_WallpaperSet _self;
  final $Res Function(Request_WallpaperSet) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? target = null,}) {
  return _then(Request_WallpaperSet(
target: null == target ? _self.target : target // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_WallpaperNext extends Request {
  const Request_WallpaperNext(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperNext);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.wallpaperNext()';
}


}




/// @nodoc


class Request_WallpaperPrev extends Request {
  const Request_WallpaperPrev(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperPrev);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.wallpaperPrev()';
}


}




/// @nodoc


class Request_WallpaperList extends Request {
  const Request_WallpaperList({this.folder}): super._();
  

 final  String? folder;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WallpaperListCopyWith<Request_WallpaperList> get copyWith => _$Request_WallpaperListCopyWithImpl<Request_WallpaperList>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperList&&(identical(other.folder, folder) || other.folder == folder));
}


@override
int get hashCode => Object.hash(runtimeType,folder);

@override
String toString() {
  return 'Request.wallpaperList(folder: $folder)';
}


}

/// @nodoc
abstract mixin class $Request_WallpaperListCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WallpaperListCopyWith(Request_WallpaperList value, $Res Function(Request_WallpaperList) _then) = _$Request_WallpaperListCopyWithImpl;
@useResult
$Res call({
 String? folder
});




}
/// @nodoc
class _$Request_WallpaperListCopyWithImpl<$Res>
    implements $Request_WallpaperListCopyWith<$Res> {
  _$Request_WallpaperListCopyWithImpl(this._self, this._then);

  final Request_WallpaperList _self;
  final $Res Function(Request_WallpaperList) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? folder = freezed,}) {
  return _then(Request_WallpaperList(
folder: freezed == folder ? _self.folder : folder // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class Request_WallpaperCurrent extends Request {
  const Request_WallpaperCurrent(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperCurrent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'Request.wallpaperCurrent()';
}


}




/// @nodoc


class Request_WallpaperFavourite extends Request {
  const Request_WallpaperFavourite({required this.path, required this.favourite}): super._();
  

 final  String path;
 final  bool favourite;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WallpaperFavouriteCopyWith<Request_WallpaperFavourite> get copyWith => _$Request_WallpaperFavouriteCopyWithImpl<Request_WallpaperFavourite>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperFavourite&&(identical(other.path, path) || other.path == path)&&(identical(other.favourite, favourite) || other.favourite == favourite));
}


@override
int get hashCode => Object.hash(runtimeType,path,favourite);

@override
String toString() {
  return 'Request.wallpaperFavourite(path: $path, favourite: $favourite)';
}


}

/// @nodoc
abstract mixin class $Request_WallpaperFavouriteCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WallpaperFavouriteCopyWith(Request_WallpaperFavourite value, $Res Function(Request_WallpaperFavourite) _then) = _$Request_WallpaperFavouriteCopyWithImpl;
@useResult
$Res call({
 String path, bool favourite
});




}
/// @nodoc
class _$Request_WallpaperFavouriteCopyWithImpl<$Res>
    implements $Request_WallpaperFavouriteCopyWith<$Res> {
  _$Request_WallpaperFavouriteCopyWithImpl(this._self, this._then);

  final Request_WallpaperFavourite _self;
  final $Res Function(Request_WallpaperFavourite) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? path = null,Object? favourite = null,}) {
  return _then(Request_WallpaperFavourite(
path: null == path ? _self.path : path // ignore: cast_nullable_to_non_nullable
as String,favourite: null == favourite ? _self.favourite : favourite // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class Request_WallpaperPalette extends Request {
  const Request_WallpaperPalette({required this.path}): super._();
  

 final  String path;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WallpaperPaletteCopyWith<Request_WallpaperPalette> get copyWith => _$Request_WallpaperPaletteCopyWithImpl<Request_WallpaperPalette>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperPalette&&(identical(other.path, path) || other.path == path));
}


@override
int get hashCode => Object.hash(runtimeType,path);

@override
String toString() {
  return 'Request.wallpaperPalette(path: $path)';
}


}

/// @nodoc
abstract mixin class $Request_WallpaperPaletteCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WallpaperPaletteCopyWith(Request_WallpaperPalette value, $Res Function(Request_WallpaperPalette) _then) = _$Request_WallpaperPaletteCopyWithImpl;
@useResult
$Res call({
 String path
});




}
/// @nodoc
class _$Request_WallpaperPaletteCopyWithImpl<$Res>
    implements $Request_WallpaperPaletteCopyWith<$Res> {
  _$Request_WallpaperPaletteCopyWithImpl(this._self, this._then);

  final Request_WallpaperPalette _self;
  final $Res Function(Request_WallpaperPalette) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? path = null,}) {
  return _then(Request_WallpaperPalette(
path: null == path ? _self.path : path // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class Request_WallpaperSearch extends Request {
  const Request_WallpaperSearch({required this.source, required this.query, required this.anime, required this.page}): super._();
  

 final  String source;
 final  String query;
 final  bool anime;
 final  int page;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WallpaperSearchCopyWith<Request_WallpaperSearch> get copyWith => _$Request_WallpaperSearchCopyWithImpl<Request_WallpaperSearch>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperSearch&&(identical(other.source, source) || other.source == source)&&(identical(other.query, query) || other.query == query)&&(identical(other.anime, anime) || other.anime == anime)&&(identical(other.page, page) || other.page == page));
}


@override
int get hashCode => Object.hash(runtimeType,source,query,anime,page);

@override
String toString() {
  return 'Request.wallpaperSearch(source: $source, query: $query, anime: $anime, page: $page)';
}


}

/// @nodoc
abstract mixin class $Request_WallpaperSearchCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WallpaperSearchCopyWith(Request_WallpaperSearch value, $Res Function(Request_WallpaperSearch) _then) = _$Request_WallpaperSearchCopyWithImpl;
@useResult
$Res call({
 String source, String query, bool anime, int page
});




}
/// @nodoc
class _$Request_WallpaperSearchCopyWithImpl<$Res>
    implements $Request_WallpaperSearchCopyWith<$Res> {
  _$Request_WallpaperSearchCopyWithImpl(this._self, this._then);

  final Request_WallpaperSearch _self;
  final $Res Function(Request_WallpaperSearch) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? source = null,Object? query = null,Object? anime = null,Object? page = null,}) {
  return _then(Request_WallpaperSearch(
source: null == source ? _self.source : source // ignore: cast_nullable_to_non_nullable
as String,query: null == query ? _self.query : query // ignore: cast_nullable_to_non_nullable
as String,anime: null == anime ? _self.anime : anime // ignore: cast_nullable_to_non_nullable
as bool,page: null == page ? _self.page : page // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class Request_WallpaperDownload extends Request {
  const Request_WallpaperDownload({required this.item}): super._();
  

 final  OnlineItem item;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$Request_WallpaperDownloadCopyWith<Request_WallpaperDownload> get copyWith => _$Request_WallpaperDownloadCopyWithImpl<Request_WallpaperDownload>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is Request_WallpaperDownload&&(identical(other.item, item) || other.item == item));
}


@override
int get hashCode => Object.hash(runtimeType,item);

@override
String toString() {
  return 'Request.wallpaperDownload(item: $item)';
}


}

/// @nodoc
abstract mixin class $Request_WallpaperDownloadCopyWith<$Res> implements $RequestCopyWith<$Res> {
  factory $Request_WallpaperDownloadCopyWith(Request_WallpaperDownload value, $Res Function(Request_WallpaperDownload) _then) = _$Request_WallpaperDownloadCopyWithImpl;
@useResult
$Res call({
 OnlineItem item
});




}
/// @nodoc
class _$Request_WallpaperDownloadCopyWithImpl<$Res>
    implements $Request_WallpaperDownloadCopyWith<$Res> {
  _$Request_WallpaperDownloadCopyWithImpl(this._self, this._then);

  final Request_WallpaperDownload _self;
  final $Res Function(Request_WallpaperDownload) _then;

/// Create a copy of Request
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? item = null,}) {
  return _then(Request_WallpaperDownload(
item: null == item ? _self.item : item // ignore: cast_nullable_to_non_nullable
as OnlineItem,
  ));
}


}

// dart format on
