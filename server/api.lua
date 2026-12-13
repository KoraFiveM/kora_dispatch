-- The public server API. Every export this resource publishes is defined here so
-- the whole contract a job resource writes against is one file.
-- Exports are server-side by design: a call has to be authoritative (a client
-- must not be able to invent one, or expire someone else's), and the recipient
-- roster only exists on the server. The only client exports are the two
-- presentation ones in client/exports.lua.

Dispatch = Dispatch or {}
Dispatch.api = {}

---Wire form of a call: the subset a client is allowed to see, with the units map
---flattened into an array the UI can render directly.
---@param call table
---@return table
function Dispatch.api.toWire(call)
    local units = {}
    for _, unit in pairs(call.units) do
        units[#units + 1] = unit
    end
    table.sort(units, function(a, b)
        return a.at < b.at
    end)

    return {
        id = call.id,
        service = call.service,
        code = call.code,
        title = call.title,
        message = call.message,
        priority = call.priority,
        coords = call.coords,
        icon = call.icon,
        createdAt = call.createdAt,
        expiresAt = call.expiresAt,
        closedAt = call.closedAt,
        closeReason = call.closeReason,
        origin = call.origin,
        data = call.data,
        -- Carried so a single call can override its service's alert tone (a
        -- silent alarm should not sound like a routine call). `onAccept` is
        -- deliberately NOT carried: it is a server event name, and a client has
        -- no business knowing it.
        sound = call.sound,
        units = units,
    }
end

---Pushes a call to every currently on-duty member of its service.
---
---One TriggerClientEvent per recipient rather than a `-1` broadcast with a
---client-side filter: a broadcast would hand every connected player the
---coordinates and description of every crime in progress, which is a
---straightforward cheat feed.
---@param call table
---@param event string
---@return integer recipientCount
local function push(call, event)
    local wire = Dispatch.api.toWire(call)
    -- The server clock rides along with every push. A client's own
    -- GetGameTimer() counts its session, the server's counts server uptime, and
    -- a call's timestamps are in the latter -- so the client needs a fresh
    -- reading to keep its offset honest, including after a reconnect where it
    -- never saw a hydrate.
    local now = GetGameTimer()
    local count = 0
    for _, src in ipairs(Dispatch.recipients.sources(call.service, call.jobs)) do
        TriggerClientEvent(event, src, wire, now)
        count = count + 1
    end
    return count
end

Dispatch.api.push = push

---Whether the currently invoking resource may call the free-form, call-mutating
---API (createCall/updateCall/closeCall). Shared by all three so a resource that
---is not trusted to raise a call also cannot rewrite or silence someone else's.
---@param verb string Used only to word the refusal, e.g. 'create'/'update'/'close'.
---@return boolean ok, string|nil origin, string|nil error
local function checkTrustedCaller(verb)
    local origin = GetInvokingResource() or GetCurrentResourceName()
    if Config.trustedCallers and Config.trustedCallers[origin] ~= true then
        return false, origin, ('resource %q is not allowed to %s dispatch calls'):format(origin, verb)
    end
    return true, origin, nil
end

---Raises a new dispatch call.
---
---@param payload table See .workspace/docs/index.md for the full field list.
---@return integer|false callId
---@return integer|string recipientCount when a call was created, or the error
function Dispatch.api.createCall(payload)
    local ok, origin, trustErr = checkTrustedCaller('create')
    if not ok then
        return false, trustErr
    end

    local normalised, err = Dispatch.calls.normalise(payload, {
        priorities = Config.priorities,
        defaultPriority = Config.defaultPriority,
    })
    if not normalised then
        return false, err
    end

    local service, jobs, resolveErr = Dispatch.recipients.resolve(normalised.jobs, normalised.jobTypes)
    if not service then
        return false, resolveErr
    end

    local call = Dispatch.store.insert(normalised, service, jobs, origin)
    local count = push(call, 'kora_dispatch:client:call')

    if Config.debug then
        Kora.logging.debug('api.call_created', 'Dispatch call created', {
            callId = call.id,
            service = service,
            code = call.code or 'no-code',
            recipients = count,
            origin = tostring(origin),
        })
    end

    return call.id, count
end

---Revises an open call in place; every recipient is re-pushed with the new
---content. Use it for "the suspect vehicle is now a red Sultan", not to close.
---@param id integer
---@param patch table
---@return boolean ok, string|nil error
function Dispatch.api.updateCall(id, patch)
    local ok, _, trustErr = checkTrustedCaller('update')
    if not ok then
        return false, trustErr
    end

    local call, err = Dispatch.store.update(id, patch)
    if not call then
        return false, err
    end

    push(call, 'kora_dispatch:client:callUpdated')
    return true
end

---Closes a call. It leaves the live feed immediately and stays in history.
---@param id integer
---@param reason string|nil
---@return boolean ok, string|nil error
function Dispatch.api.closeCall(id, reason)
    local ok, _, trustErr = checkTrustedCaller('close')
    if not ok then
        return false, trustErr
    end

    local call, err = Dispatch.store.close(id, reason)
    if not call then
        return false, err
    end

    push(call, 'kora_dispatch:client:callUpdated')
    return true
end

---@param id integer
---@return table|nil
function Dispatch.api.getCall(id)
    local call = Dispatch.store.get(id)
    return call and Dispatch.api.toWire(call) or nil
end

---@param filter { service: string|nil, job: string|nil, activeOnly: boolean|nil }|nil
---@return table[]
function Dispatch.api.getCalls(filter)
    filter = filter or {}

    local services = filter.service and { filter.service } or Dispatch.store.services()
    local out = {}
    for _, service in ipairs(services) do
        for _, call in ipairs(Dispatch.store.list(service, filter)) do
            out[#out + 1] = Dispatch.api.toWire(call)
        end
    end
    return out
end

---Attaches a unit to a call at a given state, or advances them to the next state
---when `state` is omitted. Passing `false` detaches them.
---@param src integer
---@param id integer
---@param state string|false|nil
---@return string|false state The unit's new state, or false on failure.
---@return string|nil error
function Dispatch.api.setUnitState(src, id, state)
    local call = Dispatch.store.get(id)
    if not call then
        return false, Kora.lang('Error.no_call')
    end
    -- Detaching is cleanup and remains valid after closure/expiry. Every other
    -- transition is a response to a live incident and must fail closed here,
    -- regardless of what an older client happens to render.
    if state ~= false and not Dispatch.calls.isLive(call, GetGameTimer()) then
        return false, Kora.lang('Error.call_inactive')
    end

    local unit = Dispatch.recipients.unitOf(src)
    if not unit then
        return false, Kora.lang('Error.off_duty')
    end
    if not Dispatch.access.allowed(unit.job, unit.jobType) then
        return false, Kora.lang('Error.unavailable_job')
    end
    if unit.jobType ~= call.service then
        return false, Kora.lang('Error.wrong_service')
    end

    -- Service alone is not enough. A call raised against `jobs = {'police'}`
    -- never reached the sheriff's department, so a deputy must not be able to
    -- attach to it either -- otherwise the unit list shows responders who were
    -- never told about the incident.
    local invited = false
    for _, jobName in ipairs(call.jobs) do
        if jobName == unit.job then
            invited = true
            break
        end
    end
    if not invited then
        return false, Kora.lang('Error.not_invited')
    end

    local existing = call.units[tostring(src)]

    local target
    if state == false then
        target = nil
    elseif state == nil then
        target = Dispatch.calls.nextState(existing and existing.state or nil)
    else
        target = state
    end

    -- Concurrency cap. Only the ACCEPT is capped -- `not existing` and a target
    -- inside the state walk. Advancing (on scene, clear) and detaching must
    -- always be allowed, or a unit that hit the cap could never clear the call
    -- holding it there.
    -- Enforced here rather than in store.setUnitState because the store is the
    -- low-level write and is also what detachAll and the retention sweep drive;
    -- a policy check belongs on the authoritative entry point, not under it.
    local limit = Config.dispatch and Config.dispatch.maxActiveCalls
    if target and not existing and limit and limit > 0 then
        if Dispatch.store.countAttached(src, id) >= limit then
            return false,
                limit == 1 and Kora.lang('Error.active_call_limit_one') or Kora.lang(
                    'Error.active_call_limit_many',
                    limit
                )
        end
    end

    local updated, err = Dispatch.store.setUnitState(id, src, target, unit)
    if not updated then
        return false, err
    end

    -- A unit's first attach, at whichever state it reports (a unit already on
    -- scene attaches straight to on_scene), is the "accept", and the only
    -- moment an onAccept hook should fire. Later advances (on scene, clear) are
    -- progress reports, not fresh acceptances -- firing the hook again would
    -- have a house-call queue hand the same job out three times.
    if call.onAccept and not existing and target then
        TriggerEvent(call.onAccept, src, call.id, call.data)
    end

    push(updated, 'kora_dispatch:client:callUpdated')

    return target or false
end

---The on-duty roster for a service, straight from kora_core's maintained index.
---@param filter { service: string|nil, job: string|nil }|nil
---@return table[]
function Dispatch.api.getOnDutyUnits(filter)
    filter = filter or {}
    return exports.kora_core:getOnDutyRoster({ job = filter.job, jobType = filter.service })
end

exports('createCall', Dispatch.api.createCall)
exports('updateCall', Dispatch.api.updateCall)
exports('closeCall', Dispatch.api.closeCall)
exports('getCall', Dispatch.api.getCall)
exports('getCalls', Dispatch.api.getCalls)
exports('setUnitState', Dispatch.api.setUnitState)
exports('getOnDutyUnits', Dispatch.api.getOnDutyUnits)

-- A unit that dropped or went off duty cannot still be en route. Both paths
-- detach them and re-push the affected calls so everyone else's unit list stops
-- showing a responder who is not coming.
local function detach(src, shouldDetach)
    for _, id in ipairs(Dispatch.store.detachAll(src, shouldDetach)) do
        local call = Dispatch.store.get(id)
        if call then
            push(call, 'kora_dispatch:client:callUpdated')
        end
    end
end

AddEventHandler('kora_core:server:playerDropped', function(src)
    detach(src)
end)

AddEventHandler('QBCore:Server:SetDuty', function(src, onDuty)
    if not onDuty then
        detach(src)
    end
end)

-- A unit that changed job is no longer a responder for calls its new job was
-- never sent (setUnitState only attaches invited jobs). Duty-only updates keep
-- the same job name, so they leave every attachment alone.
AddEventHandler('QBCore:Server:OnJobUpdate', function(src, job)
    local name = type(job) == 'table' and job.name or nil
    if type(src) ~= 'number' or type(name) ~= 'string' then
        return
    end
    detach(src, function(call)
        for _, jobName in ipairs(call.jobs or {}) do
            if jobName == name then
                return false
            end
        end
        return true
    end)
end)

CreateThread(function()
    Kora.timers.setInterval(Dispatch.store.sweep, Config.history.sweepInterval)
end)
