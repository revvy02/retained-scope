--!native
--!optimize 2
--!strict

export type Node<T = {}> = {
	id: string | number,
	parent: Node,
	children: { [string | number]: Node },
	visited: boolean,
	cursor: number,
	deferred: { () -> () }?,
} & T

export type Accumulator<T = {}> = {
	on_enter: ((node: Node<T>) -> ())?,
	on_exit: ((node: Node<T>) -> ())?,
	resolve: ((parent: Node<T>, id: string | number) -> Node<T>?)?,
	attach: ((parent: Node<T>, node: Node<T>) -> ())?,
}

local EMPTY_CHILDREN: { [string | number]: Node } = table.freeze({}) :: any

local function prune(node: Node, on_remove: ((parent: Node, id: string | number, child: Node) -> ())?)
	local children = node.children
	if children == EMPTY_CHILDREN then
		return
	end
	local hasAny = false
	for id, child in children do
		if child.visited then
			child.visited = false
			hasAny = true
		else
			if child.children ~= EMPTY_CHILDREN then
				prune(child, on_remove)
			end
			if on_remove then
				on_remove(node, id, child)
				if children[id] ~= nil then
					hasAny = true
				end
			else
				children[id] = nil
			end
		end
	end
	if not hasAny then
		node.children = EMPTY_CHILDREN
	end
end

local function RetainedScope<T>(acc: Accumulator<T>?, rootArg: Node<T>?, stateArg: { node: Node<T> }?)
	local root: any = rootArg or { id = "__root", cursor = 0, children = EMPTY_CHILDREN, parent = nil, visited = false }
	local state = stateArg or { node = root }
	local useDirect = stateArg == nil
	local currentNode: any = root

	local on_enter = acc and acc.on_enter
	local on_exit = acc and acc.on_exit
	local resolve = acc and acc.resolve
	local attach = acc and acc.attach

	local push: <U>(id: (string | number)?) -> Node<U>
	if not (resolve or attach or on_enter) and useDirect then
		push = function<U>(id): Node<U>
			local parent = currentNode

			if not id then
				parent.cursor += 1
				id = parent.cursor
			end

			local child = parent.children[id]
			if not child then
				local pChildren = parent.children
				if pChildren == EMPTY_CHILDREN then
					pChildren = {}
					parent.children = pChildren
				end
				child = { id = id, parent = parent, children = EMPTY_CHILDREN, cursor = 0, visited = true }
				pChildren[id] = child
			else
				child.visited = true
			end

			currentNode = child
			return child :: any
		end
	else
		push = function<U>(id): Node<U>
			local parent = if useDirect then currentNode else state.node

			if not id then
				parent.cursor += 1
				id = parent.cursor
			end

			local child
			if resolve then
				child = resolve(parent, id)
			else
				child = parent.children[id]
			end

			if not child then
				child = { id = id, parent = parent, children = EMPTY_CHILDREN, cursor = 0, visited = true }
			else
				child.visited = true
			end

			if attach then
				attach(parent, child)
			else
				local pChildren = parent.children
				if pChildren == EMPTY_CHILDREN then
					pChildren = {}
					parent.children = pChildren
				end
				pChildren[id] = child
			end

			if useDirect then
				currentNode = child
			else
				state.node = child
			end

			if on_enter then
				on_enter(child)
			end

			return child :: any
		end
	end

	-- Closes the current scope, and returns its node
	local pop: <U>() -> Node<U>
	if not on_exit and useDirect then
		pop = function<U>(): Node<U>
			local current = currentNode

			-- The table is kept and emptied, so a node that defers every walk allocates it once
			local deferred = current.deferred
			if deferred and deferred[1] then
				for i = #deferred, 1, -1 do
					local fn = deferred[i]
					deferred[i] = nil
					fn()
				end
			end

			current.cursor = 0
			currentNode = current.parent

			return current :: any
		end
	else
		pop = function<U>(): Node<U>
			local current = if useDirect then currentNode else state.node

			-- The table is kept and emptied, so a node that defers every walk allocates it once
			local deferred = current.deferred
			if deferred and deferred[1] then
				for i = #deferred, 1, -1 do
					local fn = deferred[i]
					deferred[i] = nil
					fn()
				end
			end

			if on_exit then
				on_exit(current)
			end

			current.cursor = 0
			if useDirect then
				currentNode = current.parent
			else
				state.node = current.parent
			end

			return current :: any
		end
	end

	-- Runs fn when the current scope pops, after everything inside it has run; the last one
	-- deferred runs first. fn must not push or pop, since the scope is closing. (Unlike task.defer,
	-- which waits for the engine's next resumption point.)
	local function defer(fn: () -> ())
		local node = if useDirect then currentNode else state.node
		assert(node.parent ~= nil, "defer: no scope is open")
		local deferred = node.deferred
		if deferred then
			table.insert(deferred, fn)
		else
			node.deferred = { fn }
		end
	end

	local function peek<U>(): Node<U>
		return (if useDirect then currentNode else state.node) :: any
	end

	-- Marks all existing children (no arg) or one child by id as visited for this walk so prune
	-- keeps them without redrawing their subtrees.
	local function keep(id: (string | number)?): any
		local node = if useDirect then currentNode else state.node
		local children = node.children
		if children == EMPTY_CHILDREN then
			return nil
		end
		if id ~= nil then
			local child = children[id]
			if child then
				child.visited = true
			end
			return child
		end
		for _, child in children do
			child.visited = true
		end
		return nil
	end

	local scope: <U>(id: (string | number)?, fn: ((Node<U>) -> ())?) -> Node<U>
	if not (resolve or attach or on_enter or on_exit) and useDirect then
		scope = function<U>(id, fn: ((Node<U>) -> ())?): Node<U>
			if fn then
				local node = push(id)
				fn(node)
				pop()
				return node :: any
			end
			local parent = currentNode
			if not id then
				parent.cursor += 1
				id = parent.cursor
			end
			local child = parent.children[id]
			if not child then
				local pChildren = parent.children
				if pChildren == EMPTY_CHILDREN then
					pChildren = {}
					parent.children = pChildren
				end
				child = { id = id, parent = parent, children = EMPTY_CHILDREN, cursor = 0, visited = true }
				pChildren[id] = child
			else
				child.visited = true
			end
			return child :: any
		end
	else
		scope = function<U>(id, fn: ((Node<U>) -> ())?): Node<U>
			local node = push(id)
			if fn then
				fn(node)
			end
			pop()
			return node :: any
		end
	end

	return setmetatable({
		push = push,
		pop = pop,
		peek = peek,
		defer = defer,
		keep = keep,
		prune = prune,
		root = root,
		state = state,
		scope = scope,
	}, {
		__call = function(_, id, fn)
			return scope(id, fn)
		end,
	})
end

return RetainedScope
